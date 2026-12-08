import Foundation

/// Energy yield and peak power of a day, month or year.
public struct PeriodYield: Sendable, Equatable, Identifiable {
    /// `yyyy-MM-dd`, `yyyy-MM` or `yyyy`.
    public var period: String
    public var energyWh: Int
    public var peakDeciwatts: Int
    /// Number of recorded days in the period.
    public var days: Int

    public init(period: String, energyWh: Int, peakDeciwatts: Int, days: Int) {
        self.period = period
        self.energyWh = energyWh
        self.peakDeciwatts = peakDeciwatts
        self.days = days
    }

    public var id: String { period }
    public var energyKWh: Double { Double(energyWh) / 1000 }
    /// Peak AC power in watts.
    public var peakPower: Double { Double(peakDeciwatts) / 10 }
}

public enum YieldPeriod: Sendable {
    case month
    case year

    /// Length of the `yyyy-MM-dd` prefix that identifies the period.
    var keyLength: Int {
        switch self {
        case .month: 7
        case .year: 4
        }
    }
}

extension Sequence<PeriodYield> {
    /// Sums the yields into months or years, sorted by period.
    public func aggregated(by period: YieldPeriod) -> [PeriodYield] {
        var totals: [String: PeriodYield] = [:]
        for item in self {
            let key = String(item.period.prefix(period.keyLength))
            var total = totals[key] ?? PeriodYield(period: key, energyWh: 0, peakDeciwatts: 0, days: 0)
            total.energyWh += item.energyWh
            total.peakDeciwatts = Swift.max(total.peakDeciwatts, item.peakDeciwatts)
            total.days += item.days
            totals[key] = total
        }
        return totals.values.sorted { $0.period < $1.period }
    }
}
