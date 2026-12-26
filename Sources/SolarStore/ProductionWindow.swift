import Foundation

/// First and last sample of a day with power above 0 W.
public struct ProductionWindow: Sendable, Equatable {
    public var first: Date
    public var last: Date

    public init(first: Date, last: Date) {
        self.first = first
        self.last = last
    }

    /// `nil` if no sample carries power.
    public init?(samples: [DayCurve.Sample]) {
        guard let first = samples.first(where: { $0.power > 0 }),
              let last = samples.last(where: { $0.power > 0 }) else { return nil }
        self.init(first: first.date, last: last.date)
    }
}

extension DayCurve {
    public var productionWindow: ProductionWindow? {
        guard let firstIndex = deciwatts.firstIndex(where: { $0 > 0 }),
              let lastIndex = deciwatts.lastIndex(where: { $0 > 0 }) else { return nil }
        return ProductionWindow(
            first: start.addingTimeInterval(TimeInterval(firstIndex * stepSeconds)),
            last: start.addingTimeInterval(TimeInterval(lastIndex * stepSeconds))
        )
    }
}

extension ProductionWindow {
    /// Days whose production starts clearly later or ends clearly earlier than on the
    /// surrounding days, e.g. because the DTU was unreachable or restarted.
    ///
    /// Each day is compared with the median of up to `neighbours` recorded days on either
    /// side, so the rule adapts to the season and to local shading without knowing the
    /// plant's location. Today is only checked for a late start; days without any power
    /// are left alone, since they cannot be told apart from snow-covered modules.
    /// - Parameters:
    ///   - windows: Production window per `yyyy-MM-dd` key.
    ///   - today: Key of today, whose production may still go on.
    ///   - tolerance: Allowed deviation from the median; generous, since dark afternoons end early.
    public static func incompleteDays(
        in windows: [String: ProductionWindow],
        today: String,
        tolerance: Duration = .seconds(90 * 60),
        neighbours: Int = 7,
        minimumReferences: Int = 4,
        calendar: Calendar = .current
    ) -> Set<String> {
        let keys = windows.keys.sorted()
        let limit = Int(tolerance.components.seconds / 60)
        var result = Set<String>()
        for (index, key) in keys.enumerated() {
            guard let window = windows[key] else { continue }
            let references = (keys[max(0, index - neighbours)..<index] + keys[(index + 1)..<min(keys.count, index + 1 + neighbours)])
                .compactMap { windows[$0] }
            guard references.count >= minimumReferences else { continue }

            let usualFirst = median(references.map { standardMinutes(of: $0.first, calendar: calendar) })
            if standardMinutes(of: window.first, calendar: calendar) > usualFirst + limit {
                result.insert(key)
                continue
            }
            guard key != today else { continue }
            let finished = keys[max(0, index - neighbours)..<min(keys.count, index + 1 + neighbours)]
                .filter { $0 != key && $0 != today }
                .compactMap { windows[$0] }
            guard finished.count >= minimumReferences else { continue }
            let usualLast = median(finished.map { standardMinutes(of: $0.last, calendar: calendar) })
            if standardMinutes(of: window.last, calendar: calendar) < usualLast - limit {
                result.insert(key)
            }
        }
        return result
    }

    /// Minutes after midnight in standard time, so a daylight saving switch does not look like a shift by an hour.
    static func standardMinutes(of date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let local = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return local - Int(calendar.timeZone.daylightSavingTimeOffset(for: date) / 60)
    }

    static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// Typical daily production period in standard-time minutes after midnight.
public struct UsualProduction: Sendable, Equatable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// Median of the given days' windows; `nil` for fewer than `minimumDays`.
    public init?(windows: [ProductionWindow], minimumDays: Int = 4, calendar: Calendar = .current) {
        guard windows.count >= minimumDays, minimumDays > 0 else { return nil }
        start = ProductionWindow.median(windows.map { ProductionWindow.standardMinutes(of: $0.first, calendar: calendar) })
        end = ProductionWindow.median(windows.map { ProductionWindow.standardMinutes(of: $0.last, calendar: calendar) })
    }

    /// Whether the time of day of `date` lies in the period shrunk by `margin` on both sides.
    public func contains(_ date: Date, margin: Duration = .zero, calendar: Calendar = .current) -> Bool {
        let minutes = ProductionWindow.standardMinutes(of: date, calendar: calendar)
        let margin = Int(margin.components.seconds / 60)
        return minutes >= start + margin && minutes <= end - margin
    }

    /// Whether a DTU unreachable since `since` counts as an outage at `now`: it has been unreachable
    /// for at least `grace`, all of it within the period shrunk by `margin`. The margin keeps dusk,
    /// dawn and dark mornings from raising false alarms.
    public func isOutage(
        since: Date, now: Date,
        grace: Duration = .seconds(20 * 60), margin: Duration = .seconds(30 * 60),
        calendar: Calendar = .current
    ) -> Bool {
        let checkpoint = now.addingTimeInterval(-TimeInterval(grace.components.seconds))
        return since <= checkpoint
            && contains(checkpoint, margin: margin, calendar: calendar)
            && contains(now, margin: margin, calendar: calendar)
    }
}
