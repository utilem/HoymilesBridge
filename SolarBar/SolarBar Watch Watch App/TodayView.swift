import CloudKit
import SolarStore
import SolarUI
import SwiftData
import SwiftUI

/// Today's yield and power curve as synced from the Mac via iCloud.
struct TodayView: View {
    let lastImport: Date?
    @Query private var records: [DayRecord]

    init(day: String, lastImport: Date?) {
        self.lastImport = lastImport
        _records = Query(filter: #Predicate<DayRecord> { $0.day == day })
    }

    /// Duplicates may exist briefly until the next deduplication; prefer the longest curve.
    private var record: DayRecord? {
        records.max { $0.sampleCount < $1.sampleCount }
    }

    var body: some View {
        if let record {
            content(record)
        } else {
            SyncStatusView(lastImport: lastImport)
        }
    }

    private func content(_ record: DayRecord) -> some View {
        let samples = record.curve.samples
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(SolarFormat.format(Double(record.dailyEnergyWh) / 1000, digits: 2, unit: "kWh"))
                    .font(.title2.bold())
                    .foregroundStyle(.orange)
                if let last = samples.last {
                    HStack {
                        Text(SolarFormat.format(last.power, digits: 0, unit: "W"))
                        Spacer()
                        Text(last.date, format: .dateTime.hour().minute())
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                }
                PowerCurveChart(samples: samples)
                    .frame(height: 110)
                    .font(.caption2)
                Divider()
                LabeledContent("Peak", value: SolarFormat.format(Double(record.peakPowerDeciwatts) / 10, digits: 0, unit: "W"))
                LabeledContent("Lifetime", value: SolarFormat.format(Double(record.totalEnergyWh) / 1000, digits: 1, unit: "kWh"))
                if let lastImport {
                    LabeledContent("Synced", value: lastImport.formatted(date: .omitted, time: .shortened))
                }
            }
            .monospacedDigit()
        }
    }
}

/// Shown while today's record is missing, to tell "nothing imported" from "imports arrive but are stale".
private struct SyncStatusView: View {
    let lastImport: Date?
    @Environment(\.modelContext) private var context
    @State private var localDays = 0
    @State private var latestDay: String?
    @State private var account: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Label("No data for today yet", systemImage: "sun.horizon")
                    .font(.headline)
                Divider()
                LabeledContent("Synced", value: lastImport?.formatted(date: .omitted, time: .shortened) ?? String(localized: "Not yet"))
                LabeledContent("Local days", value: localDays.formatted())
                LabeledContent("Latest day", value: latestDay ?? "–")
                LabeledContent("iCloud", value: account ?? "…")
            }
            .font(.footnote)
        }
        .task(id: lastImport) { await refresh() }
    }

    private func refresh() async {
        localDays = (try? context.fetchCount(FetchDescriptor<DayRecord>())) ?? 0
        var latest = FetchDescriptor<DayRecord>(sortBy: [SortDescriptor(\.day, order: .reverse)])
        latest.fetchLimit = 1
        latest.propertiesToFetch = [\.day]
        latestDay = (try? context.fetch(latest))?.first?.day
        do {
            let status = try await CKContainer(identifier: SolarStoreContainer.cloudKitContainerIdentifier).accountStatus()
            account = switch status {
            case .available: String(localized: "Available")
            case .noAccount: String(localized: "No account")
            case .restricted: String(localized: "Restricted")
            case .temporarilyUnavailable: String(localized: "Temporarily unavailable")
            case .couldNotDetermine: String(localized: "Unknown")
            @unknown default: String(localized: "Unknown")
            }
        } catch {
            account = error.localizedDescription
        }
    }
}
