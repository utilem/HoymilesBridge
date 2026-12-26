import AppKit
import CoreData
import Foundation
import HAPKit
import HoymilesKit
import Observation
import os
import SolarStore
import SolarUI
import SwiftData
import UserNotifications
import WidgetKit

nonisolated enum Log {
    static let subsystem = "local.hoymiles-bridge"
    static let bridge = Logger(subsystem: subsystem, category: "bridge")
    static let hap = Logger(subsystem: subsystem, category: "hap")
    static let dtu = Logger(subsystem: subsystem, category: "dtu")
}

/// Runs the HomeKit light sensor (1 W = 1 lux), polls the DTU and stores today's
/// power curve as a `DayRecord`.
@MainActor
@Observable
final class BridgeService {
    enum DTUStatus {
        case connecting, online, offline
    }

    private static let hostKey = "dtuHost"
    /// The curve is fetched instead of the live data at most this often while online.
    private static let historyInterval: TimeInterval = 15 * 60

    private(set) var dtuStatus = DTUStatus.connecting {
        didSet { updateSleepPrevention() }
    }
    private(set) var power: Double?
    private(set) var dailyEnergyWh: Int?
    /// Lifetime energy of the inverter.
    private(set) var totalEnergyWh: Int?
    private(set) var lastUpdate: Date?
    private(set) var lastHistoryFetch: Date?
    private(set) var lastError: String?
    /// Last live reading (PV ports, temperature, grid voltage); `nil` while the DTU is offline.
    private(set) var realData: RealDataNew?
    /// Today's stored curve extended by the live readings taken since the last curve fetch.
    private(set) var todaySamples: [DayCurve.Sample] = []
    /// Serial numbers and firmware versions; fetched once per polling session, kept while offline.
    private(set) var deviceInformation: DeviceInformation?
    private(set) var isHomeKitRunning = false
    /// Only set while the accessory is not paired with the Home app.
    private(set) var setupCode: String?
    /// The DTU stopped answering during the usual production period; cleared by the next successful request.
    private(set) var isOutage = false

    var host: String {
        didSet {
            guard host != oldValue else { return }
            UserDefaults.standard.set(host, forKey: Self.hostKey)
            SharedDTUAddress.publish(host)
            startPolling()
        }
    }

    let modelContainer: ModelContainer
    private var server: HAPServer?
    private let liveServer = LiveServer()
    private var pollingTask: Task<Void, Never>?
    private var needsInformation = true
    private var sleepActivity: (any NSObjectProtocol)?
    private var wakeObservation: NotificationCenter.ObservationToken?
    private var exportObservation: Task<Void, Never>?
    /// Runs from the first save not yet followed by a CloudKit export until the next export.
    private var exportWatchdog: Task<Void, Never>?
    private var isExportStalled = false
    /// First failed request since the last successful one; reset after waking up.
    private var unreachableSince: Date?
    /// Production period of the last days, computed once per day.
    private var usualProduction: (day: String, value: UsualProduction?)?

    init() {
        let storedHost = UserDefaults.standard.string(forKey: Self.hostKey) ?? ""
        host = storedHost
        // Also shares addresses set before the iPhone could read them.
        if !storedHost.isEmpty { SharedDTUAddress.publish(storedHost) }
        modelContainer = Self.makeModelContainer()
        loadTodayCurve()
        updateSleepPrevention()
        liveServer.start()
        wakeObservation = NSWorkspace.shared.notificationCenter.addObserver(
            of: NSWorkspace.shared, for: .didWake
        ) { [weak self] _ in
            Log.bridge.notice("System woke up – polling the DTU right away")
            self?.startPolling()
        }
        Task {
            await startHomeKit()
            startPolling()
        }
        Task { await CloudKitDiagnostics.logDayRecords() }
        // Asked up front, so the first outage alert is not lost to the permission prompt.
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        exportObservation = Task { [weak self] in await self?.observeExports() }
    }

    // MARK: - HomeKit

    private func startHomeKit() async {
        // Same file as the former `hoymiles-bridge` LaunchAgent, so the existing pairing is kept.
        let storage = HAPStorage(applicationName: "HoymilesBridge")
        do {
            var state = try storage.loadOrCreate()
            // A changed database (e.g. the added outage sensor) increments c#, keeping the pairing.
            state.adopt(.lightSensor(
                name: "Balkonkraftwerk", manufacturer: "Hoymiles", model: "HMS-W-2T",
                serialNumber: state.identity.deviceID, firmwareRevision: "1.0.8",
                faultSensorName: "Solar-Erfassung"
            ))
            try storage.save(state)
            let setupCode = state.setupCode.description

            let server = HAPServer(
                state: state,
                advertisement: HAPAdvertisement(name: "Balkonkraftwerk", model: "HMS-W-2T"),
                onStateChanged: { [weak self] newState in
                    do {
                        try storage.save(newState)
                    } catch {
                        Log.bridge.error("Saving state failed: \(String(describing: error), privacy: .public)")
                    }
                    let code = newState.isPaired ? nil : setupCode
                    Task { @MainActor in self?.setupCode = code }
                },
                log: { line in Log.hap.info("\(line, privacy: .public)") }
            )
            try await server.start()
            await server.setValue(HAPAccessoryDatabase.faultContact(isOutage), for: HAPAccessoryDatabase.faultContactID)
            self.server = server
            self.setupCode = state.isPaired ? nil : setupCode
            isHomeKitRunning = true
            Log.bridge.notice("HomeKit bridge running on port 51826, DTU \(self.host, privacy: .public)")
        } catch {
            lastError = "HomeKit: \(error)"
            Log.bridge.error("HomeKit startup failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func publish(watts: Double) async {
        await server?.setValue(HAPAccessoryDatabase.lightLevel(lux: watts), for: HAPAccessoryDatabase.lightLevelID)
    }

    /// Pushes the current state to iPhones connected via Bonjour.
    private func publishLiveSnapshot() {
        discardPreviousDay()
        liveServer.publish(LiveSnapshot(
            date: lastUpdate ?? .now, isOnline: dtuStatus == .online, power: power ?? 0,
            dailyEnergyWh: dailyEnergyWh ?? 0, totalEnergyWh: totalEnergyWh,
            realData: realData, samples: todaySamples
        ))
    }

    // MARK: - DTU polling

    private func startPolling() {
        pollingTask?.cancel()
        guard !host.isEmpty else {
            dtuStatus = .offline
            return
        }
        dtuStatus = .connecting
        lastHistoryFetch = nil
        needsInformation = true
        // Failures before a sleep or address change say nothing about the time in between.
        unreachableSince = nil
        let client = DTUClient(host: host)
        pollingTask = Task { await poll(client) }
    }

    private func poll(_ client: DTUClient) async {
        var schedule = PollingSchedule()
        while !Task.isCancelled {
            discardPreviousDay()
            do {
                // One request per cycle: when the curve is due it replaces the live data,
                // because its last sample and daily energy carry the same information.
                if isHistoryDue {
                    try await fetchHistory(client)
                } else if needsInformation, realData != nil {
                    // Attempted only once per session, so a decoding problem cannot block the live data.
                    // Waits for the first live reading, since the firmware versions only show up in Details.
                    needsInformation = false
                    try await fetchInformation(client)
                } else {
                    let data = try await client.realData()
                    guard !Task.isCancelled else { return }
                    update(power: data.power, dailyEnergyWh: Int(data.dtuDailyEnergy))
                    realData = data
                    let portsTotal = data.pvPorts.reduce(0) { $0 + Int($1.energyTotal) }
                    if portsTotal > 0 { totalEnergyWh = portsTotal }
                    appendLiveSample(power: data.power)
                    Log.dtu.info("\(String(format: "%7.1f W", data.power), privacy: .public)")
                }
                if schedule.isOffline { Log.dtu.notice("DTU reachable again") }
                schedule.recordSuccess()
                dtuStatus = .online
                lastError = nil
                unreachableSince = nil
                await updateOutage()
                await publish(watts: power ?? 0)
                publishLiveSnapshot()
            } catch {
                guard !Task.isCancelled else { return }
                if unreachableSince == nil { unreachableSince = .now }
                await updateOutage()
                // At night the DTU has no power; after a few failures report 0 W and poll less often.
                if schedule.recordFailure() {
                    Log.dtu.notice("DTU offline – reporting 0 W")
                    dtuStatus = .offline
                    power = 0
                    realData = nil
                    lastHistoryFetch = nil
                    await publish(watts: 0)
                    publishLiveSnapshot()
                } else if !schedule.isOffline {
                    lastError = "\(error)"
                    Log.dtu.error("Error: \(String(describing: error), privacy: .public)")
                }
            }
            do {
                try await Task.sleep(for: schedule.nextDelay)
            } catch {
                return
            }
        }
    }

    private var isHistoryDue: Bool {
        guard let lastHistoryFetch else { return true }
        return Date.now.timeIntervalSince(lastHistoryFetch) >= Self.historyInterval
    }

    private func fetchHistory(_ client: DTUClient) async throws {
        let history = try await client.histPower()
        guard !Task.isCancelled else { return }
        lastHistoryFetch = .now
        update(power: history.relativePower, dailyEnergyWh: Int(history.dailyEnergy))
        if history.totalEnergy > 0 { totalEnergyWh = Int(history.totalEnergy) }

        let curve = DayCurve(history)
        guard !curve.deciwatts.isEmpty else { return }
        todaySamples = Calendar.current.isDateInToday(curve.end) ? curve.samples : []
        do {
            let context = modelContainer.mainContext
            let record = try context.upsert(curve)
            try context.save()
            armExportWatchdog()
            WidgetCenter.shared.reloadAllTimelines()
            Log.dtu.notice("Stored \(record.sampleCount) samples for \(record.day, privacy: .public)")
        } catch {
            lastError = "Store: \(error)"
            Log.bridge.error("Storing the day curve failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func fetchInformation(_ client: DTUClient) async throws {
        let info = try await client.information()
        guard !Task.isCancelled else { return }
        deviceInformation = info
        let inverters = info.inverters
            .map { "\($0.serialNumberHex) \($0.softwareVersion)/\($0.hardwareVersion)" }
            .joined(separator: ", ")
        Log.dtu.notice("DTU \(info.dtuSerialNumber, privacy: .public) \(info.dtu.softwareVersion, privacy: .public)/\(info.dtu.hardwareVersion, privacy: .public), inverters: \(inverters, privacy: .public)")
    }

    private func update(power: Double, dailyEnergyWh: Int) {
        self.power = power
        self.dailyEnergyWh = dailyEnergyWh
        lastUpdate = .now
    }

    /// While the DTU stays offline past midnight (it usually is at night), yesterday's curve
    /// and yield would otherwise remain and be shown and published as today's.
    private func discardPreviousDay() {
        let calendar = Calendar.current
        if let first = todaySamples.first, !calendar.isDateInToday(first.date) {
            todaySamples = []
        }
        if let lastUpdate, !calendar.isDateInToday(lastUpdate) {
            dailyEnergyWh = nil
        }
    }

    private func appendLiveSample(power: Double) {
        let now = Date.now
        if let first = todaySamples.first, !Calendar.current.isDate(first.date, inSameDayAs: now) {
            todaySamples = []
        }
        todaySamples.append(DayCurve.Sample(date: now, power: power))
    }

    /// Shows the stored curve and lifetime energy right after launch, before the first curve fetch.
    private func loadTodayCurve() {
        do {
            let context = modelContainer.mainContext
            let day = DayRecord.dayKey(for: .now)
            todaySamples = try context.dayRecord(for: day)?.curve.samples ?? []
            var latest = FetchDescriptor<DayRecord>(sortBy: [SortDescriptor(\.day, order: .reverse)])
            latest.fetchLimit = 1
            if let record = try context.fetch(latest).first, record.totalEnergyWh > 0 {
                totalEnergyWh = record.totalEnergyWh
            }
        } catch {
            Log.bridge.error("Loading today's curve failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Outage

    private static let outageNotificationID = "dtu-outage"

    /// Raises one alert per outage – a Mac notification and the Home app's contact sensor – and clears
    /// it once the DTU answers again. An outage that lasts past dusk stays raised overnight.
    private func updateOutage() async {
        if !isOutage, let since = unreachableSince, currentUsualProduction()?.isOutage(since: since, now: .now) == true {
            isOutage = true
            Log.bridge.error("DTU unreachable since \(since, privacy: .public) during the usual production period")
            await server?.setValue(HAPAccessoryDatabase.faultContact(true), for: HAPAccessoryDatabase.faultContactID)
            await postOutageNotification(since: since)
        } else if isOutage, unreachableSince == nil {
            isOutage = false
            Log.bridge.notice("Outage over – DTU answers again")
            await server?.setValue(HAPAccessoryDatabase.faultContact(false), for: HAPAccessoryDatabase.faultContactID)
            await postOutageNotification(since: nil)
        }
        updateSleepPrevention()
    }

    /// Median production window of the last stored days before today.
    private func currentUsualProduction() -> UsualProduction? {
        let today = DayRecord.dayKey(for: .now)
        if let usualProduction, usualProduction.day == today { return usualProduction.value }
        var descriptor = FetchDescriptor<DayRecord>(
            predicate: #Predicate { $0.day < today },
            sortBy: [SortDescriptor(\.day, order: .reverse)]
        )
        descriptor.fetchLimit = 7
        let windows = ((try? modelContainer.mainContext.fetch(descriptor)) ?? []).compactMap(\.curve.productionWindow)
        let value = UsualProduction(windows: windows)
        usualProduction = (today, value)
        return value
    }

    /// Both messages share one identifier, so the recovery replaces the alert in Notification Center.
    /// - Parameter since: Start of the outage; `nil` once it is over.
    private func postOutageNotification(since: Date?) async {
        let center = UNUserNotificationCenter.current()
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
            let content = UNMutableNotificationContent()
            if let since {
                let time = since.formatted(date: Calendar.current.isDateInToday(since) ? .omitted : .abbreviated, time: .shortened)
                content.title = String(localized: "Solar data not recorded")
                content.body = String(localized: "The DTU has not answered since \(time).")
                content.sound = .default
            } else {
                content.title = String(localized: "Solar data recorded again")
                content.body = String(localized: "The DTU answers again.")
            }
            try await center.add(UNNotificationRequest(identifier: Self.outageNotificationID, content: content, trigger: nil))
        } catch {
            Log.bridge.error("Outage notification failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Sleep

    /// Keeps the Mac from idle-sleeping while the inverter produces, so the curve is captured until
    /// dusk. Also held while connecting, so a scheduled wake (`pmset repeat`) lasts until the first
    /// request has either succeeded or the DTU counts as offline, and during the usual production
    /// period, so an outage is noticed and the curve fetched once the DTU is back.
    private func updateSleepPrevention() {
        let shouldPrevent = dtuStatus != .offline || currentUsualProduction()?.contains(.now) == true
        if shouldPrevent, sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled,
                reason: "Recording the balcony solar power curve"
            )
            Log.bridge.notice("Preventing idle sleep")
        } else if !shouldPrevent, let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
            Log.bridge.notice("Allowing idle sleep")
        }
    }

    // MARK: - Persistence

    /// Pre-CloudKit store next to `accessory.json`; imported once and kept as a backup.
    private static let legacyStoreURL = URL.applicationSupportDirectory
        .appending(path: "HoymilesBridge/SolarStore.store")
    private static let legacyImportedKey = "legacyStoreImported"

    /// Shared App Group store synced via CloudKit; falls back to local-only, then to memory.
    private static func makeModelContainer() -> ModelContainer {
        let container: ModelContainer
        do {
            container = try SolarStoreContainer.make(syncsWithCloudKit: true)
        } catch {
            Log.bridge.error("Opening the CloudKit store failed: \(String(describing: error), privacy: .public)")
            do {
                container = try SolarStoreContainer.make(syncsWithCloudKit: false)
            } catch {
                Log.bridge.error("Opening the store failed, using memory only: \(String(describing: error), privacy: .public)")
                // Creating an in-memory container for a valid model does not fail in practice.
                return try! ModelContainer(for: DayRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            }
        }
        importLegacyStore(into: container)
        do {
            let context = container.mainContext
            let deleted = try context.deduplicateDayRecords()
            if deleted > 0 {
                try context.save()
                Log.bridge.notice("Removed \(deleted) duplicate day records")
            }
        } catch {
            Log.bridge.error("Deduplicating day records failed: \(String(describing: error), privacy: .public)")
        }
        return container
    }

    // MARK: - CloudKit export watchdog

    /// The system scheduler sometimes stops running Core Data's CloudKit export task while the menu
    /// bar app stays in the background (also while awake), so the curve silently stops syncing.
    /// A relaunch in the background exports right away.
    private static let exportTimeout: Duration = .seconds(5 * 60)
    /// Prevents a relaunch loop in case a relaunch does not help.
    private static let minimumRelaunchInterval: TimeInterval = 60 * 60
    private static let lastRelaunchKey = "lastExportRelaunch"

    private func armExportWatchdog() {
        guard exportWatchdog == nil else { return }
        let savedAt = Date.now
        exportWatchdog = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.exportTimeout)
            } catch {
                return
            }
            guard let self else { return }
            // The next save arms a new watchdog, so a suppressed relaunch is retried later.
            exportWatchdog = nil
            if !isExportStalled {
                isExportStalled = true
                Log.bridge.error(
                    "CloudKit export stalled: nothing exported since the save at \(savedAt.formatted(date: .omitted, time: .standard), privacy: .public)"
                )
            }
            relaunchToRestartExport()
        }
    }

    private func relaunchToRestartExport() {
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: Self.lastRelaunchKey) as? Date,
           Date.now.timeIntervalSince(last) < Self.minimumRelaunchInterval {
            return
        }
        // Waits until this process has exited, so the new instance can bind the HAP port;
        // `open -g` keeps it in the background.
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = [
            "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.5; done; exec /usr/bin/open -g \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        do {
            try helper.run()
        } catch {
            Log.bridge.error("Relaunching failed: \(String(describing: error), privacy: .public)")
            return
        }
        defaults.set(Date.now, forKey: Self.lastRelaunchKey)
        Log.bridge.notice("Relaunching to restart the CloudKit export")
        NSApplication.shared.terminate(nil)
    }

    private func observeExports() async {
        let events = NotificationCenter.default.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
        for await notification in events {
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event,
                  event.type == .export, event.endDate != nil
            else { continue }
            if let error = event.error {
                Log.bridge.error("CloudKit export failed: \(String(describing: error), privacy: .public)")
                continue
            }
            exportWatchdog?.cancel()
            exportWatchdog = nil
            if isExportStalled {
                isExportStalled = false
                Log.bridge.notice("CloudKit export resumed")
            }
        }
    }

    /// Copies the records into the shared store as new objects, so CloudKit exports them.
    private static func importLegacyStore(into container: ModelContainer) {
        guard !UserDefaults.standard.bool(forKey: legacyImportedKey),
              FileManager.default.fileExists(atPath: legacyStoreURL.path(percentEncoded: false))
        else { return }
        do {
            let legacy = try ModelContainer(
                for: DayRecord.self,
                configurations: ModelConfiguration(url: legacyStoreURL, cloudKitDatabase: .none)
            )
            let records = try ModelContext(legacy).fetch(FetchDescriptor<DayRecord>())
            let context = container.mainContext
            for record in records where record.sampleCount > 0 {
                try context.upsert(record.curve, now: record.updatedAt)
            }
            try context.save()
            UserDefaults.standard.set(true, forKey: legacyImportedKey)
            Log.bridge.notice("Imported \(records.count) day records from the local store")
        } catch {
            Log.bridge.error("Importing the local store failed: \(String(describing: error), privacy: .public)")
        }
    }
}
