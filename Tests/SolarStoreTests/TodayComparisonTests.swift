import Foundation
import Testing
@testable import SolarStore

private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}()

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

/// Constant power from 9:00 to 16:00, one sample per minute.
private func day(_ day: Int, watts: Double) -> [DayCurve.Sample] {
    (0...(7 * 60)).map { DayCurve.Sample(date: date(day, 9).addingTimeInterval(TimeInterval($0 * 60)), power: watts) }
}

@Test func energyIsIntegratedUpToTheTimeOfDay() {
    let samples = day(20, watts: 60)
    #expect(TodayComparison.energyWh(of: samples, upToMinute: nil, calendar: berlin) == 420)
    #expect(TodayComparison.energyWh(of: samples, upToMinute: 12 * 60, calendar: berlin) == 180)
}

@Test func gapsCountAsNoPower() {
    let samples = [
        DayCurve.Sample(date: date(20, 9), power: 60),
        DayCurve.Sample(date: date(20, 10), power: 60),
    ]
    #expect(TodayComparison.energyWh(of: samples, upToMinute: nil, calendar: berlin) == 0)
}

/// At noon today has 20 % more than the references had by noon, although less than their whole day.
@Test func comparesWithTheSameTimeOfDay() {
    let references = [day(20, watts: 50), day(21, watts: 50), day(22, watts: 50)]
    let today = day(26, watts: 60).filter { $0.date <= date(26, 12) }
    let comparison = TodayComparison(today: today, references: references, now: date(26, 12), calendar: berlin)
    #expect(comparison?.referenceDays == 3)
    #expect(abs((comparison?.change ?? 0) - 0.2) < 1e-9)
}

@Test func earlyMorningAndFewDaysAreNotCompared() {
    let references = [day(20, watts: 50), day(21, watts: 50), day(22, watts: 50)]
    #expect(TodayComparison(today: [], references: references, now: date(26, 9, 20), calendar: berlin) == nil)
    #expect(TodayComparison(today: [], references: Array(references.prefix(2)), now: date(26, 12), calendar: berlin) == nil)
}
