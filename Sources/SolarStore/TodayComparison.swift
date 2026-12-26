import Foundation

/// Today's yield so far compared with other days' yield up to the same time of day, so a
/// morning value is not set against whole days.
public struct TodayComparison: Sendable, Equatable {
    /// Relative difference, e.g. 0.12 for 12 % more than the reference days.
    public var change: Double
    public var referenceDays: Int

    public init(change: Double, referenceDays: Int) {
        self.change = change
        self.referenceDays = referenceDays
    }

    /// `nil` with fewer than `minimumDays` references or while the references had produced less
    /// than a tenth of their daily yield by this time (early morning values would swing wildly).
    public init?(
        today: [DayCurve.Sample], references: [[DayCurve.Sample]], now: Date,
        minimumDays: Int = 3, calendar: Calendar = .current
    ) {
        guard references.count >= minimumDays, minimumDays > 0 else { return nil }
        let limit = Self.minuteOfDay(now, calendar: calendar)
        let referenceSoFar = references.map { Self.energyWh(of: $0, upToMinute: limit, calendar: calendar) }
        let referenceTotal = references.map { Self.energyWh(of: $0, upToMinute: nil, calendar: calendar) }
        let meanSoFar = referenceSoFar.reduce(0, +) / Double(references.count)
        let meanTotal = referenceTotal.reduce(0, +) / Double(references.count)
        guard meanSoFar > 0, meanSoFar >= meanTotal / 10 else { return nil }
        let todaySoFar = Self.energyWh(of: today, upToMinute: limit, calendar: calendar)
        self.init(change: todaySoFar / meanSoFar - 1, referenceDays: references.count)
    }

    /// Trapezoidal energy of the samples up to the given minute of the day; gaps over 10 minutes
    /// count as 0 W, since the DTU omits the night.
    static func energyWh(of samples: [DayCurve.Sample], upToMinute limit: Int?, calendar: Calendar) -> Double {
        let included = limit.map { limit in samples.filter { minuteOfDay($0.date, calendar: calendar) <= limit } } ?? samples
        var energy = 0.0
        for (previous, next) in zip(included, included.dropFirst()) {
            let seconds = next.date.timeIntervalSince(previous.date)
            guard seconds > 0, seconds <= 600 else { continue }
            energy += (previous.power + next.power) / 2 * seconds / 3600
        }
        return energy
    }

    static func minuteOfDay(_ date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
}
