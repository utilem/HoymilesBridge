import SolarStore
import SolarUI
import SwiftData
import SwiftUI

/// Today's yield and power curve: live from the Mac while it is reachable via Bonjour,
/// otherwise as uploaded by the Mac via CloudKit (every 15 minutes while the inverter is online).
struct TodayView: View {
    let lastImport: Date?
    let liveClient: LiveClient
    @Query private var records: [DayRecord]
    /// This month's days before today, plus a week before the month for judging completeness.
    @Query private var recentRecords: [DayRecord]
    private let day: String
    @State private var showsInverter = false
#if WEATHERKIT
    @AppStorage("showsWeather") private var showsWeather = true
    @State private var weather = WeatherForecastService()
    @Environment(\.scenePhase) private var scenePhase
#endif
    
    init(day: String, lastImport: Date?, liveClient: LiveClient) {
        self.lastImport = lastImport
        self.liveClient = liveClient
        self.day = day
        _records = Query(filter: #Predicate<DayRecord> { $0.day == day })
        let calendar = Calendar.current
        let monthStart = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
        let from = DayRecord.dayKey(for: calendar.date(byAdding: .day, value: -7, to: monthStart) ?? monthStart)
        _recentRecords = Query(filter: #Predicate<DayRecord> { $0.day >= from && $0.day < day })
    }

    /// Today against the complete days of this month up to the same time of day.
    private func monthComparison(today samples: [DayCurve.Sample]) -> TodayComparison? {
        var windows: [String: ProductionWindow] = [:]
        var curves: [String: [DayCurve.Sample]] = [:]
        for record in recentRecords where (curves[record.day]?.count ?? -1) < record.sampleCount {
            let curve = record.curve
            curves[record.day] = curve.samples
            windows[record.day] = curve.productionWindow
        }
        if let window = ProductionWindow(samples: samples) { windows[day] = window }
        let incomplete = ProductionWindow.incompleteDays(in: windows, today: day)
        let month = day.prefix(7)
        let references = curves
            .filter { $0.key.hasPrefix(month) && !incomplete.contains($0.key) }
            .map(\.value)
        return TodayComparison(today: samples, references: references, now: .now)
    }
    
    /// Duplicates may exist briefly until the next deduplication; prefer the longest curve.
    private var record: DayRecord? {
        records.max { $0.sampleCount < $1.sampleCount }
    }
    
    /// Only while connected and only for today (after midnight the Mac still reports yesterday until the DTU wakes up).
    private var live: LiveSnapshot? {
        guard liveClient.isConnected, let snapshot = liveClient.snapshot,
              Calendar.current.isDateInToday(snapshot.date)
                else { return nil }
        return snapshot
    }
    
    var body: some View {
        Group {
            if record != nil || live != nil {
                content(record: record, live: live)
            } else {
                ContentUnavailableView {
                    Label("No data for today yet", systemImage: "sun.horizon")
                } description: {
                    Text("SolarBar on the Mac uploads the power curve every 15 minutes while the inverter is online.")
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showsInverter = true
                } label: {
                    Label("Inverter", systemImage: "info.circle")
                }
            }
        }
        .sheet(isPresented: $showsInverter) {
            InverterView()
        }
#if WEATHERKIT
        .toolbar {
            if PlantLocation.stored != nil {
                Toggle(isOn: $showsWeather) {
                    Label("Weather forecast", systemImage: "cloud.sun")
                }
            }
        }
        // Also on activation: the location may have just arrived via iCloud.
        .task(id: scenePhase == .active && showsWeather) {
            if scenePhase == .active, showsWeather { await weather.refresh() }
        }
#endif
    }
    
    private var forecast: [ForecastHour] {
#if WEATHERKIT
        showsWeather ? weather.hours : []
#else
        []
#endif
    }
    
    private func content(record: DayRecord?, live: LiveSnapshot?) -> some View {
        let liveSamples = live?.samples ?? []
        // Older Macs may still send yesterday's curve after midnight; never show it as today's.
        let samples = (liveSamples.isEmpty ? record?.curve.samples ?? [] : liveSamples)
            .filter { Calendar.current.isDateInToday($0.date) }
        let current = live.flatMap { $0.isOnline ? DayCurve.Sample(date: $0.date, power: $0.power) : nil } ?? samples.last
        let dailyEnergyWh = live?.dailyEnergyWh ?? record?.dailyEnergyWh ?? 0
        let totalEnergyWh = live?.totalEnergyWh ?? record?.totalEnergyWh
        let showsLiveSection = live.map { $0.isOnline && !$0.ports.isEmpty } ?? false
        return List {
            Section {
                // One row, so the comparison sits right under the yield it describes.
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(SolarFormat.format(Double(dailyEnergyWh) / 1000, digits: 2, unit: "kWh"))
                            .font(.largeTitle.bold())
                        Spacer()
                        if let current {
                            VStack(alignment: .trailing) {
                                Text(SolarFormat.format(current.power, digits: 0, unit: "W"))
                                    .font(.title3)
                                Text(current.date, format: .dateTime.hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .monospacedDigit()
                    if let comparison = monthComparison(today: samples) {
                        comparisonLabel(comparison)
                    }
                }
                PowerCurveChart(samples: samples, forecast: forecast, marksPeak: true)
                    .frame(height: 240)
            } footer: {
                HStack {
                    if live == nil, let record {
                        Text("Updated \(record.updatedAt.formatted(date: .omitted, time: .shortened))")
                    } else if let live, !showsLiveSection {
                        sourceLabel(live)
                    }
#if WEATHERKIT
                    if !forecast.isEmpty {
                        Spacer()
                        WeatherAttributionView(service: weather)
                    }
#endif
                }
            }
            if let live, showsLiveSection {
                liveSection(live)
            }
            // Its footer names the lifetime yield, which then no longer needs a row of its own.
            ImpactSection(
                todayKWh: Double(dailyEnergyWh) / 1000,
                lifetimeKWh: totalEnergyWh.flatMap { $0 > 0 ? Double($0) / 1000 : nil }
            )
            Section {
                if let peak = samples.max(by: { $0.power < $1.power }) {
                    LabeledContent("Peak") {
                        Text("\(SolarFormat.format(peak.power, digits: 0, unit: "W")) at \(peak.date.formatted(date: .omitted, time: .shortened))")
                    }
                }
                if let totalEnergyWh, totalEnergyWh <= 0 {
                    LabeledContent("Lifetime", value: SolarFormat.format(Double(totalEnergyWh) / 1000, digits: 1, unit: "kWh"))
                }
                if let lastImport {
                    LabeledContent("Last iCloud sync", value: lastImport.formatted(date: .omitted, time: .shortened))
                }
            }
            .monospacedDigit()
        }
    }
    
    /// Differences within ±3 % count as average.
    @ViewBuilder
    private func comparisonLabel(_ comparison: TodayComparison) -> some View {
        let month = Date.now.formatted(.dateTime.month(.wide))
        let percent = abs(comparison.change).formatted(.percent.precision(.fractionLength(0)))
        Group {
            if comparison.change >= 0.03 {
                Label("\(percent) above the \(month) average by this time", systemImage: "arrow.up.right")
            } else if comparison.change <= -0.03 {
                Label("\(percent) below the \(month) average by this time", systemImage: "arrow.down.right")
            } else {
                Label("On par with the \(month) average by this time", systemImage: "equal")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    /// Mirrors the DTU status reported by the Mac, so the iPhone shows "Offline" exactly when the Mac does.
    @ViewBuilder
    private func sourceLabel(_ live: LiveSnapshot) -> some View {
        let server = liveClient.serverName ?? "Mac"
        if live.isOnline {
            Label("Live · \(server)", systemImage: "dot.radiowaves.left.and.right")
                .symbolEffect(.variableColor.iterative, options: .repeating)
        } else {
            Label("Offline · \(server)", systemImage: "moon.zzz")
        }
    }
    
    private func liveSection(_ live: LiveSnapshot) -> some View {
        Section {
            LivePortsView(snapshot: live)
                .padding(.vertical, 4)
        } header: {
            sourceLabel(live)
        }
    }
}
