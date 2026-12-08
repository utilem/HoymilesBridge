import Foundation
import SwiftData

/// One day of the plant's power curve.
///
/// CloudKit-compatible: every attribute has a default and there is no unique
/// constraint, so duplicates per `day` can appear after a sync and are merged
/// manually (see `ModelContext.dayRecord(for:)`).
@Model
public final class DayRecord {
    /// Local calendar day, `yyyy-MM-dd`.
    public var day: String = ""
    public var absoluteStart: Date = Date(timeIntervalSince1970: 0)
    public var stepSeconds: Int = 60
    /// Samples as UInt16 little-endian in 0.1 W.
    public var powerCurve: Data = Data()
    public var dailyEnergyWh: Int = 0
    public var totalEnergyWh: Int = 0
    public var peakPowerDeciwatts: Int = 0
    public var updatedAt: Date = Date(timeIntervalSince1970: 0)

    public init(day: String) {
        self.day = day
    }

    public var sampleCount: Int { powerCurve.count / 2 }

    public var curve: DayCurve {
        DayCurve(
            start: absoluteStart,
            stepSeconds: stepSeconds,
            deciwatts: DayCurve.decode(powerCurve),
            dailyEnergyWh: dailyEnergyWh,
            totalEnergyWh: totalEnergyWh
        )
    }

    public var summary: PeriodYield {
        PeriodYield(period: day, energyWh: dailyEnergyWh, peakDeciwatts: peakPowerDeciwatts, days: 1)
    }

    func apply(_ curve: DayCurve, updatedAt: Date) {
        absoluteStart = curve.start
        stepSeconds = curve.stepSeconds
        powerCurve = DayCurve.encode(curve.deciwatts)
        dailyEnergyWh = curve.dailyEnergyWh
        totalEnergyWh = curve.totalEnergyWh
        peakPowerDeciwatts = curve.peakDeciwatts
        self.updatedAt = updatedAt
    }

    /// Survivor rule for duplicates: the longer curve wins, then the newer update.
    func isPreferred(over other: DayRecord) -> Bool {
        if sampleCount != other.sampleCount { return sampleCount > other.sampleCount }
        return updatedAt > other.updatedAt
    }

    /// `yyyy-MM-dd` of `date` in the calendar's time zone.
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
