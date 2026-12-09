import CoreData
import Foundation
import Observation
import os
import SolarStore
import SwiftData
import WidgetKit

/// Opens the CloudKit-synced store for the read-only apps (iPhone, Watch). They never write
/// curves (only the Mac does), they only merge duplicate day records that CloudKit imports can produce.
@MainActor
@Observable
public final class SolarStoreService {
    public let modelContainer: ModelContainer

    /// End of the last successful CloudKit import in this session.
    public private(set) var lastImport: Date?

    @ObservationIgnored private var importObservation: Task<Void, Never>?

    private static let log = Logger(subsystem: "local.hoymiles-bridge", category: "store")

    /// Starts observing imports right away (not from a view), so background launches via silent
    /// push, which connect no scene, still reload the widgets.
    public init() {
        modelContainer = Self.makeModelContainer()
        deduplicate()
        importObservation = Task { [weak self] in await self?.observeImports() }
    }

    /// Merges duplicates; the survivor rule is deterministic, so running it on several devices is safe.
    public func deduplicate() {
        let context = modelContainer.mainContext
        do {
            let deleted = try context.deduplicateDayRecords()
            if deleted > 0 {
                try context.save()
                Self.log.notice("Removed \(deleted) duplicate day records")
            }
        } catch {
            Self.log.error("Deduplicating day records failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Deduplicates and reloads the widgets after every finished CloudKit import.
    private func observeImports() async {
        let events = NotificationCenter.default.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
        for await notification in events {
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event,
                  event.type == .import, let endDate = event.endDate
            else { continue }
            if let error = event.error {
                Self.log.error("CloudKit import failed: \(String(describing: error), privacy: .public)")
                continue
            }
            lastImport = endDate
            Self.log.notice("CloudKit import finished")
            deduplicate()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Shared App Group store synced via CloudKit; falls back to local-only, then to memory.
    private static func makeModelContainer() -> ModelContainer {
        do {
            return try SolarStoreContainer.make(syncsWithCloudKit: true)
        } catch {
            log.error("Opening the CloudKit store failed: \(String(describing: error), privacy: .public)")
        }
        do {
            return try SolarStoreContainer.make(syncsWithCloudKit: false)
        } catch {
            log.error("Opening the store failed, using memory only: \(String(describing: error), privacy: .public)")
            // Creating an in-memory container for a valid model does not fail in practice.
            return try! ModelContainer(for: DayRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
    }
}
