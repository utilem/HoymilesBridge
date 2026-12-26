import Charts
import SolarStore
import SwiftUI

/// AC power over the course of one day.
public struct PowerCurveChart: View {
    let samples: [DayCurve.Sample]
    let showsAxes: Bool
    /// Daylight hours only; the chart then spans the whole daylight period.
    let forecast: [ForecastHour]
    let marksPeak: Bool
    @State private var selectedDate: Date?

    /// Space above the curve for the weather symbols, as a fraction of the peak power.
    private static let forecastHeadroom = 1.35
    private static let hour: TimeInterval = 3600

    /// - Parameters:
    ///   - showsAxes: Pass `false` for tiny layouts such as watch complications.
    ///     Hovering or dragging over the curve shows single values only when axes are shown.
    ///   - forecast: Hourly weather drawn behind the curve; night hours are ignored.
    ///   - marksPeak: Marks the highest sample with a dot and its value, hidden while a value is selected.
    public init(samples: [DayCurve.Sample], showsAxes: Bool = true, forecast: [ForecastHour] = [], marksPeak: Bool = false) {
        self.samples = samples
        self.showsAxes = showsAxes
        self.marksPeak = marksPeak
        // The hour in which the sun rises can be reported as night; keep it, too.
        self.forecast = forecast.indices.filter { index in
            forecast[index].isDaylight || (index + 1 < forecast.count && forecast[index + 1].isDaylight)
        }
        .map { forecast[$0] }
    }

    /// Daylight plus any recorded samples outside of it.
    private var forecastDomain: ClosedRange<Date>? {
        guard let first = forecast.first, let last = forecast.last else { return nil }
        let lower = min(first.date, samples.first?.date ?? first.date)
        let upper = max(last.date.addingTimeInterval(Self.hour), samples.last?.date ?? last.date)
        return lower...upper
    }

    private var forecastPowerDomain: ClosedRange<Double> {
        let peak = samples.map(\.power).max() ?? 0
        return 0...(max(peak, 10) * Self.forecastHeadroom)
    }

    /// The recorded sample closest to the hovered or touched point in time.
    private var selectedSample: DayCurve.Sample? {
        guard let selectedDate else { return nil }
        return samples.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
    }

    /// The first sample with the highest power, if marked and nothing is selected.
    private var shownPeak: DayCurve.Sample? {
        guard marksPeak, selectedSample == nil,
              let peak = samples.max(by: { $0.power < $1.power }), peak.power > 0 else { return nil }
        return samples.first { $0.power == peak.power }
    }

    public var body: some View {
        if let forecastDomain {
            chart
                .chartXScale(domain: forecastDomain)
                .chartYScale(domain: forecastPowerDomain)
        } else {
            chart
        }
    }

    private var chart: some View {
        Chart {
            ForEach(forecast) { hour in
                RectangleMark(
                    xStart: .value(Text("Time", bundle: .module), hour.date),
                    xEnd: .value(Text("Time", bundle: .module), hour.date.addingTimeInterval(Self.hour))
                )
                .foregroundStyle(.gray.opacity(0.3 * hour.cloudCover))
            }
            ForEach(samples, id: \.date) { sample in
                AreaMark(
                    x: .value(Text("Time", bundle: .module), sample.date),
                    y: .value(Text("Power", bundle: .module), sample.power)
                )
                .foregroundStyle(.linearGradient(
                    colors: [.orange.opacity(0.4), .orange.opacity(0.05)],
                    startPoint: .top, endPoint: .bottom
                ))
                LineMark(
                    x: .value(Text("Time", bundle: .module), sample.date),
                    y: .value(Text("Power", bundle: .module), sample.power)
                )
                .foregroundStyle(.orange)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if let selected = selectedSample {
                RuleMark(x: .value(Text("Time", bundle: .module), selected.date))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(
                    x: .value(Text("Time", bundle: .module), selected.date),
                    y: .value(Text("Power", bundle: .module), selected.power)
                )
                .foregroundStyle(.orange)
                .symbolSize(40)
            }
            if let peak = shownPeak {
                PointMark(
                    x: .value(Text("Time", bundle: .module), peak.date),
                    y: .value(Text("Power", bundle: .module), peak.power)
                )
                .foregroundStyle(.orange)
                .symbolSize(30)
            }
        }
        .chartXSelection(value: showsAxes ? $selectedDate : .constant(nil))
        // A plain SwiftUI overlay instead of a chart annotation, which rendered
        // unreadable or invisible in the macOS popover.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if !forecast.isEmpty, let plotFrame = proxy.plotFrame {
                    forecastSymbols(proxy: proxy, plot: geometry[plotFrame])
                }
                if let peak = shownPeak, let plotFrame = proxy.plotFrame,
                   let x = proxy.position(forX: peak.date), let y = proxy.position(forY: peak.power) {
                    let plot = geometry[plotFrame]
                    // Kept inside the plot, so a peak at the edge or the top stays readable.
                    Text(SolarFormat.format(peak.power, digits: 0, unit: "W"))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                        .fixedSize()
                        .position(
                            x: min(max(plot.minX + x, plot.minX + 22), plot.maxX - 22),
                            y: max(plot.minY + y - 11, plot.minY + 6)
                        )
                }
                if let selected = selectedSample,
                   let plotFrame = proxy.plotFrame,
                   let x = proxy.position(forX: selected.date) {
                    let plot = geometry[plotFrame]
                    let ruleX = plot.minX + x
                    // Place the label beside the rule, on the side with more room.
                    let leadsRule = x < plot.width / 2
                    selectionLabel(for: selected)
                        .alignmentGuide(.leading) { label in
                            leadsRule ? -(ruleX + 4) : label.width - (ruleX - 4)
                        }
                        .alignmentGuide(.top) { _ in -(plot.minY + (forecast.isEmpty ? 2 : 20)) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .allowsHitTesting(false)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(Self.hourLabel(for: date))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let watts = value.as(Double.self) {
                        Text(verbatim: "\(watts.formatted(.number.precision(.fractionLength(0)))) W")
                    }
                }
            }
        }
        .chartXAxis(showsAxes ? .automatic : .hidden)
        .chartYAxis(showsAxes ? .automatic : .hidden)
        .overlay {
            if samples.isEmpty {
                Text("No curve recorded yet", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// One weather symbol per hour along the top of the plot; every second hour if space is tight.
    private func forecastSymbols(proxy: ChartProxy, plot: CGRect) -> some View {
        let spacing = plot.width / CGFloat(max(forecast.count, 1))
        let step = spacing < 16 ? 2 : 1
        let shown = forecast.enumerated().filter { $0.offset % step == 0 }.map(\.element)
        return ForEach(shown) { hour in
            if let x = proxy.position(forX: hour.date.addingTimeInterval(Self.hour * Double(step) / 2)) {
                if #available(iOS 26.0, *), #available(macOS 26.0, *), #available(watchOS 26.0, *) {
                        Image(systemName: hour.symbolName + ".fill")
                            .symbolRenderingMode(.multicolor)
                            .symbolColorRenderingMode(.gradient)
                            .font(.caption2)
                            .position(x: plot.minX + x, y: plot.minY + 8)
                } else {
                    Image(systemName: hour.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.caption2)
                        .position(x: plot.minX + x, y: plot.minY + 8)
                }
            }
        }
    }

    /// `.dateTime.hour()` pads 24-hour locales ("08 Uhr" next to "11 Uhr"), so those get the bare hour.
    private static func hourLabel(for date: Date) -> String {
        switch Locale.current.hourCycle {
        case .zeroToTwentyThree, .oneToTwentyFour:
            let hour = Calendar.current.component(.hour, from: date)
            return String(localized: "\(hour):00", bundle: .module, comment: "Hour on the time axis, 24-hour clock")
        default:
            return date.formatted(.dateTime.hour())
        }
    }

    private func selectionLabel(for sample: DayCurve.Sample) -> some View {
        HStack(spacing: 4) {
            Text(sample.date.formatted(.dateTime.hour().minute()))
                .foregroundStyle(.secondary)
            Text(SolarFormat.format(sample.power, digits: 1, unit: "W"))
                .fontWeight(.semibold)
        }
        .font(.caption)
        .monospacedDigit()
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        // Materials render as solid black inside chart annotations, so use an opaque fill.
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(.background)
                .stroke(.quaternary)
                .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
        }
    }
}
