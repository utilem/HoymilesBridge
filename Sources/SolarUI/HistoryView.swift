import Charts
import SolarStore
import SwiftData
import SwiftUI

/// Daily yields of a month or monthly yields of a year; in the month view a
/// clicked day shows its power curve.
public struct HistoryView: View {
    private enum Scope: Hashable {
        case month, year
    }
    
    @Query(sort: \DayRecord.day) private var records: [DayRecord]
    @State private var scope = Scope.month
    @State private var anchor = Date.now
    @State private var selectedDate: Date?
    @State private var pinnedDay: String?
    /// Cached, since it needs every stored curve decoded.
    @State private var recordWindows: [String: ProductionWindow] = [:]
    @State private var incompleteDays: Set<String> = []
    @AppStorage(ElectricityPrice.key) private var localPrice = 0.0
    private let live: LiveSnapshot?
    
    /// - Parameter live: The Mac's live data on the iPhone; replaces today's CloudKit copy, which can lag behind by hours.
    public init(live: LiveSnapshot? = nil) {
        self.live = live
    }
    
    /// The Mac window grows with its content; on the iPhone the charts get fixed heights
    /// and scroll, since landscape is too low for both.
    public var body: some View {
        Group {
#if os(macOS)
            content
                .padding()
                .frame(minWidth: 680, minHeight: scope == .month ? 520 : 320)
#else
            ScrollView {
                content
                    .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
#endif
        }
        .onChange(of: selectedDate) { _, date in
            if let date { pinnedDay = DayRecord.dayKey(for: date) }
        }
        .onChange(of: records.map(\.updatedAt), initial: true) {
            recordWindows = Dictionary(
                records.compactMap { record in record.curve.productionWindow.map { (record.day, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            updateIncompleteDays()
        }
        .onChange(of: live?.date) { updateIncompleteDays() }
    }
    
    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            summary
            yieldChart
#if os(macOS)
                .frame(minHeight: 180)
#else
                .frame(height: 220)
#endif
            if scope == .month {
                Divider()
                dayDetail
#if os(macOS)
                    .frame(minHeight: 180)
#else
                    .frame(height: 280)
#endif
            }
        }
    }
    
    // MARK: - Sections
    
    /// One row on the Mac; two rows on the narrower iPhone.
    @ViewBuilder
    private var toolbar: some View {
#if os(macOS)
        HStack {
            scopePicker
                .fixedSize()
            Spacer()
            periodNavigation
            Spacer()
            todayButton
        }
#else
        VStack(spacing: 12) {
            HStack {
                scopePicker
                todayButton
            }
            periodNavigation
        }
#endif
    }
    
    private var scopePicker: some View {
        Picker(String(localized: "Period", bundle: .module), selection: $scope) {
            Text("Month", bundle: .module).tag(Scope.month)
            Text("Year", bundle: .module).tag(Scope.year)
        }
#if !os(watchOS)
        .pickerStyle(.segmented)
#endif
        .labelsHidden()
    }
    
    private var periodNavigation: some View {
        HStack {
            Button(String(localized: "Previous", bundle: .module), systemImage: "chevron.left") { move(by: -1) }
                .labelStyle(.iconOnly)
            Text(title)
                .font(.headline)
                .frame(minWidth: 140)
            Button(String(localized: "Next", bundle: .module), systemImage: "chevron.right") { move(by: 1) }
                .labelStyle(.iconOnly)
                .disabled(isCurrentPeriod)
        }
    }
    
    private var todayButton: some View {
        Button(String(localized: "Today", bundle: .module)) {
            anchor = .now
            pinnedDay = nil
        }
        .disabled(isCurrentPeriod)
    }
    
    /// A row on the Mac; a two-column grid on the iPhone.
    @ViewBuilder
    private var summary: some View {
#if os(macOS)
        HStack(spacing: 32) { statistics }
#else
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 12) { statistics }
#endif
    }
    
    /// Incomplete days and today count towards energy and peak, but not towards the average.
    @ViewBuilder
    private var statistics: some View {
        let days = periodDays
        let energyWh = Double(days.reduce(0) { $0 + $1.energyWh })
        let incompleteCount = days.count { incompleteDays.contains($0.period) }
        let average = dailyAverage(of: days)
        let projection = monthProjection(days: days, average: average)
        // The running month is compared by its projection, finished months by their yield.
        statistic("Energy", value: SolarFormat.format(energyWh / 1000, digits: 2, unit: "kWh"),
                  detail: isCurrentPeriod ? nil : previousMonthComparison(energyWh))
        statistic("Days recorded", value: days.count.formatted(),
                  detail: incompleteCount > 0 ? String(localized: "\(incompleteCount) incomplete", bundle: .module) : nil)
        statistic("Peak", value: SolarFormat.format(days.map(\.peakPower).max() ?? 0, digits: 0, unit: "W"))
        if let average {
            statistic("Daily average", value: SolarFormat.format(average / 1000, digits: 2, unit: "kWh"))
        }
        if let projection {
            statistic("Month-end projection", value: "≈ " + SolarFormat.format(projection / 1000, digits: 1, unit: "kWh"),
                      detail: previousMonthComparison(projection))
        }
        if energyWh > 0 {
            let impact = EnergyEquivalents(kWh: energyWh / 1000)
            let co2 = "≈ " + impact.co2Kilograms.formatted(.number.precision(.significantDigits(1...2))) + " kg"
            // The price may only have been entered on another device, e.g. the iPhone.
            if let price = localPrice > 0 ? localPrice : ElectricityPrice.stored {
                statistic("Saved", value: "≈ " + ElectricityPrice.formatted(savings: impact.savings(pricePerKWh: price)),
                          detail: co2 + " CO₂")
            } else {
                statistic("CO₂ avoided", value: co2)
            }
        }
    }

    /// E.g. "+12 % vs. November"; `nil` outside the month view or without data for the previous month.
    private func previousMonthComparison(_ energyWh: Double) -> String? {
        guard scope == .month,
              let previous = Calendar.current.date(byAdding: .month, value: -1, to: anchor) else { return nil }
        let key = String(DayRecord.dayKey(for: previous).prefix(7))
        let previousWh = daySummaries.filter { $0.period.hasPrefix(key) }.reduce(0) { $0 + $1.energyWh }
        guard previousWh > 0 else { return nil }
        let change = (energyWh / Double(previousWh) - 1)
            .formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
        return String(localized: "\(change) vs. \(previous.formatted(.dateTime.month(.wide)))", bundle: .module)
    }

    /// Best and weakest complete day of the month before today; `nil` with fewer than three.
    private var extremeDays: (best: String, weakest: String)? {
        guard scope == .month else { return nil }
        let today = DayRecord.dayKey(for: .now)
        let complete = periodDays.filter { $0.period < today && !incompleteDays.contains($0.period) }
        guard complete.count >= 3,
              let best = complete.max(by: { $0.energyWh < $1.energyWh }),
              let weakest = complete.min(by: { $0.energyWh < $1.energyWh }) else { return nil }
        return (best.period, weakest.period)
    }
    
    private var yieldChart: some View {
        let shownPeriod = shownDay?.period
        let extremes = extremeDays
        return Chart(periodYields) { yield in
            if let date = Self.date(fromKey: yield.period) {
                let isIncomplete = scope == .month && incompleteDays.contains(yield.period)
                BarMark(
                    x: .value(Text("Date", bundle: .module), date, unit: scope == .month ? .day : .month),
                    y: .value(Text("Energy", bundle: .module), yield.energyKWh)
                )
                .foregroundStyle(Color.orange.opacity((yield.period == shownPeriod ? 1 : 0.6) * (isIncomplete ? 0.45 : 1)))
                .annotation(position: .top, spacing: 2) {
                    if isIncomplete {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Incomplete", bundle: .module))
                    } else if yield.period == extremes?.best {
                        Image(systemName: "arrowtriangle.up.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                            .accessibilityLabel(Text("Best day", bundle: .module))
                    } else if yield.period == extremes?.weakest {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Weakest day", bundle: .module))
                    }
                }
            }
        }
        .chartXScale(domain: periodInterval.start...periodInterval.end)
        .chartXAxis {
            if scope == .month {
                AxisMarks(values: dayAxisValues) {
                    AxisValueLabel(format: .dateTime.day())
                }
            } else {
                AxisMarks(values: .stride(by: .month)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let kWh = value.as(Double.self) {
                        Text(SolarFormat.format(kWh, digits: 1, unit: "kWh"))
                    }
                }
            }
        }
        .chartXSelection(value: scope == .month ? $selectedDate : .constant(nil))
        .overlay {
            if periodYields.isEmpty {
                Text("No data for this period", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        }
    }
    
    @ViewBuilder
    private var dayDetail: some View {
        if let day = shownDay, let date = Self.date(fromKey: day.period) {
            VStack(alignment: .leading, spacing: 8) {
#if os(macOS)
                HStack {
                    dayNavigation(day: day.period, date: date)
                    Spacer()
                    dayFigures(day)
                }
#else
                dayNavigation(day: day.period, date: date)
                dayFigures(day)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
#endif
                incompleteHint(day: day.period)
                PowerCurveChart(samples: samples(for: day.period), marksPeak: true)
            }
        } else {
#if os(macOS)
            Text("Click a day to show its power curve", bundle: .module)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
#else
            Text("Tap a day to show its power curve", bundle: .module)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
#endif
        }
    }
    
    /// Steps through the recorded days, also across month boundaries, since the bars are too thin to hit reliably.
    private func dayNavigation(day: String, date: Date) -> some View {
        let days = daySummaries
        let previous = days.last { $0.period < day }
        let next = days.first { $0.period > day }
        return HStack {
            Button(String(localized: "Previous day", bundle: .module), systemImage: "chevron.left") { show(previous) }
                .disabled(previous == nil)
#if os(macOS)
            Text(date.formatted(date: .complete, time: .omitted))
                .font(.headline)
#else
            Text(date.formatted(.dateTime.weekday().day().month()))
                .font(.headline)
                .frame(minWidth: 110)
#endif
            Button(String(localized: "Next day", bundle: .module), systemImage: "chevron.right") { show(next) }
                .disabled(next == nil)
        }
        .labelStyle(.iconOnly)
#if !os(macOS)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
#endif
    }
    
    private func dayFigures(_ day: PeriodYield) -> some View {
        HStack {
            Text(SolarFormat.format(day.energyKWh, digits: 2, unit: "kWh"))
            Text(verbatim: "·")
            Text("Peak \(SolarFormat.format(day.peakPower, digits: 0, unit: "W"))", bundle: .module)
        }
        .monospacedDigit()
    }
    
    @ViewBuilder
    private func incompleteHint(day: String) -> some View {
        if incompleteDays.contains(day), let window = windows[day] {
            let first = window.first.formatted(date: .omitted, time: .shortened)
            let last = window.last.formatted(date: .omitted, time: .shortened)
            Label {
                if day == DayRecord.dayKey(for: .now) {
                    Text("Incomplete recording: power only since \(first)", bundle: .module)
                } else {
                    Text("Incomplete recording: power only from \(first) to \(last)", bundle: .module)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func statistic(_ title: LocalizedStringKey, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title, bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3)
                .monospacedDigit()
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
    
    // MARK: - Data
    
    /// `yyyy-MM` or `yyyy` of the shown period.
    private var periodKey: String {
        String(DayRecord.dayKey(for: anchor).prefix(scope == .month ? 7 : 4))
    }
    
    /// Today's live data, as long as it belongs to today and carries a curve.
    private var liveToday: (summary: PeriodYield, samples: [DayCurve.Sample])? {
        guard let live, Calendar.current.isDateInToday(live.date) else { return nil }
        let samples = live.samples
        guard let peak = samples.map(\.power).max() else { return nil }
        let summary = PeriodYield(
            period: DayRecord.dayKey(for: live.date), energyWh: live.dailyEnergyWh,
            peakDeciwatts: Int((peak * 10).rounded()), days: 1
        )
        return (summary, samples)
    }
    
    /// All recorded days in ascending order, today's taken from the live data if available.
    private var daySummaries: [PeriodYield] {
        var days = records.map(\.summary)
        if let today = liveToday?.summary {
            days.removeAll { $0.period == today.period }
            days.append(today)
            days.sort { $0.period < $1.period }
        }
        return days
    }
    
    /// Recorded days of the shown month or year.
    private var periodDays: [PeriodYield] {
        daySummaries.filter { $0.period.hasPrefix(periodKey) }
    }

    /// Days of the month or months of the year.
    private var periodYields: [PeriodYield] {
        scope == .month ? periodDays : periodDays.aggregated(by: .month)
    }

    /// Production windows of the stored days, today's from the live data if available.
    private var windows: [String: ProductionWindow] {
        var windows = recordWindows
        if let today = liveToday {
            windows[today.summary.period] = ProductionWindow(samples: today.samples)
        }
        return windows
    }

    private func updateIncompleteDays() {
        incompleteDays = ProductionWindow.incompleteDays(in: windows, today: DayRecord.dayKey(for: .now))
    }

    /// Mean yield in Wh of the complete days before today; `nil` without any.
    private func dailyAverage(of days: [PeriodYield]) -> Double? {
        let today = DayRecord.dayKey(for: .now)
        let complete = days.filter { $0.period < today && !incompleteDays.contains($0.period) }
        guard !complete.isEmpty else { return nil }
        return Double(complete.reduce(0) { $0 + $1.energyWh }) / Double(complete.count)
    }

    /// Yield in Wh expected by the end of the current month: the days before today as recorded,
    /// today and the remaining days at the daily average.
    private func monthProjection(days: [PeriodYield], average: Double?) -> Double? {
        guard scope == .month, isCurrentPeriod, let average,
              let daysInMonth = Calendar.current.range(of: .day, in: .month, for: .now)?.count else { return nil }
        let today = DayRecord.dayKey(for: .now)
        let recorded = days.filter { $0.period < today }.reduce(0) { $0 + $1.energyWh }
        let remaining = daysInMonth - Calendar.current.component(.day, from: .now) + 1
        return Double(recorded) + average * Double(remaining)
    }
    
    /// The clicked day, otherwise the latest recorded day of the month.
    private var shownDay: PeriodYield? {
        guard scope == .month else { return nil }
        let days = periodYields
        return days.first { $0.period == pinnedDay } ?? days.last
    }
    
    private func samples(for day: String) -> [DayCurve.Sample] {
        if let today = liveToday, today.summary.period == day { return today.samples }
        return records.first { $0.day == day }?.curve.samples ?? []
    }
    
    private var periodInterval: DateInterval {
        Calendar.current.dateInterval(of: scope == .month ? .month : .year, for: anchor)
        ?? DateInterval(start: anchor, duration: 0)
    }
    
    /// Noon of every fifth day, so the labels sit under the bars instead of between them.
    private var dayAxisValues: [Date] {
        let calendar = Calendar.current
        let days = calendar.range(of: .day, in: .month, for: anchor)?.count ?? 30
        return stride(from: 0, to: days, by: 5).compactMap {
            calendar.date(byAdding: DateComponents(day: $0, hour: 12), to: periodInterval.start)
        }
    }
    
    private var isCurrentPeriod: Bool {
        periodInterval.contains(.now)
    }
    
    private var title: String {
        scope == .month
        ? anchor.formatted(.dateTime.month(.wide).year())
        : anchor.formatted(.dateTime.year())
    }
    
    private func move(by value: Int) {
        let component: Calendar.Component = scope == .month ? .month : .year
        if let date = Calendar.current.date(byAdding: component, value: value, to: anchor) {
            anchor = date
            pinnedDay = nil
        }
    }
    
    /// Pins the day and switches to its month if needed.
    private func show(_ day: PeriodYield?) {
        guard let day, let date = Self.date(fromKey: day.period) else { return }
        anchor = date
        pinnedDay = day.period
    }
    
    /// Start of the period described by a `yyyy-MM-dd`, `yyyy-MM` or `yyyy` key.
    private static func date(fromKey key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard let year = parts.first else { return nil }
        return Calendar.current.date(from: DateComponents(
            year: year,
            month: parts.count > 1 ? parts[1] : 1,
            day: parts.count > 2 ? parts[2] : 1
        ))
    }
}
