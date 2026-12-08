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
            ContentUnavailableView("No data for today yet", systemImage: "sun.horizon")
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
