import SolarStore
import SwiftData
import SwiftUI
import WidgetKit

/// Today's yield and power curve, read from the shared App Group store.
/// Embedded by the macOS and iOS widget extensions.
public struct TodayWidget: Widget {
    public static let kind = "TodayWidget"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName(Text("Solar Today", bundle: .module))
        .description(Text("Today's yield and power curve.", bundle: .module))
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
#if os(watchOS)
        [.accessoryRectangular, .accessoryCircular, .accessoryInline]
#else
        [.systemSmall, .systemMedium]
#endif
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    /// Nil while no curve has been stored for today.
    let curve: DayCurve?
}

struct TodayProvider: TimelineProvider {
    /// The apps reload the timeline after every new curve; this is only a safety net.
    private static let refreshInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> TodayEntry {
        TodayEntry(date: .now, curve: Self.sampleCurve)
    }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        let entry = context.isPreview ? placeholder(in: context) : Self.currentEntry()
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let entry = Self.currentEntry()
        let calendar = Calendar.current
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: entry.date) ?? entry.date)
        let next = min(entry.date.addingTimeInterval(Self.refreshInterval), tomorrow)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    /// Read-only: the widget never saves and never deduplicates; it takes the longest curve of today.
    private static func currentEntry() -> TodayEntry {
        let now = Date.now
        let day = DayRecord.dayKey(for: now)
        do {
            let container = try SolarStoreContainer.make(syncsWithCloudKit: false)
            let context = ModelContext(container)
            let records = try context.fetch(FetchDescriptor<DayRecord>(predicate: #Predicate { $0.day == day }))
            let record = records.max { $0.sampleCount < $1.sampleCount }
            return TodayEntry(date: now, curve: record?.curve)
        } catch {
            return TodayEntry(date: now, curve: nil)
        }
    }

    /// Bell-shaped day for the widget gallery.
    private static var sampleCurve: DayCurve {
        let start = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: .now) ?? .now
        let deciwatts = (0..<600).map { minute in
            UInt16(8000 * max(0, sin(Double(minute) / 600 * .pi)))
        }
        return DayCurve(start: start, stepSeconds: 60, deciwatts: deciwatts, dailyEnergyWh: 3100, totalEnergyWh: 0)
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family
    
    var body: some View {
#if os(watchOS)
        accessory
#else
        system
#endif
    }
    
    // MARK: - watchOS complications
    
#if os(watchOS)
    @ViewBuilder
    private var accessory: some View {
        let curve = entry.curve
        let energy = curve.map { SolarFormat.format(Double($0.dailyEnergyWh) / 1000, digits: 2, unit: "kWh") }
        switch family {
        case .accessoryInline:
            Label(energy ?? String(localized: "No data", bundle: .module), systemImage: "sun.max.fill")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "sun.max.fill")
                        .font(.caption)
                        .widgetAccentable()
                    if let curve {
                        Text((Double(curve.dailyEnergyWh) / 1000).formatted(.number.precision(.fractionLength(1))))
                            .font(.headline)
                            .minimumScaleFactor(0.6)
                        Text(verbatim: "kWh")
                            .font(.caption2)
                    } else {
                        Text(verbatim: "–")
                    }
                }
                .monospacedDigit()
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Label(energy ?? String(localized: "No data for today yet", bundle: .module), systemImage: "sun.max.fill")
                        .font(.headline)
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    if let last = curve?.samples.last {
                        Text(SolarFormat.format(last.power, digits: 0, unit: "W"))
                            .font(.caption)
                    }
                }
                .monospacedDigit()
                if let curve {
                    PowerCurveChart(samples: curve.samples, showsAxes: false)
                }
            }
        }
    }
#endif
    
    // MARK: - iOS/macOS widgets
    
#if !os(watchOS)
    @ViewBuilder
    private var system: some View {
        if let curve = entry.curve {
            switch family {
            case .systemMedium:
                HStack(spacing: 12) {
                    summary(curve)
                        .frame(maxWidth: 110, alignment: .leading)
                    PowerCurveChart(samples: curve.samples)
                }
            default:
                summary(curve)
            }
        } else {
            VStack(alignment: .leading) {
                header
                Spacer()
                Text("No data for today yet", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    private var header: some View {
        Label(String(localized: "Solar", bundle: .module), systemImage: "sun.max.fill")
            .font(.caption.bold())
            .foregroundStyle(.orange)
    }
    
    private func summary(_ curve: DayCurve) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            Spacer()
            Text(SolarFormat.format(Double(curve.dailyEnergyWh) / 1000, digits: 2, unit: "kWh"))
                .font(.title2.bold())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let last = curve.samples.last {
                Text(SolarFormat.format(last.power, digits: 0, unit: "W"))
                    .font(.subheadline)
                sampleAge(last.date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    /// "12 minutes ago", kept current by the system without timeline reloads.
    @ViewBuilder
    private func sampleAge(_ date: Date) -> some View {
        if #available(iOS 18, macOS 15, watchOS 11, *) {
            Text(.currentDate, format: .reference(to: date, allowedFields: [.hour, .minute]))
        } else {
            Text(date, format: .dateTime.hour().minute())
        }
    }
#endif
}
