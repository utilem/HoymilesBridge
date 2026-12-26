import Foundation
import Testing
@testable import SolarStore

private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}()

private func date(month: Int = 12, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}

private func key(month: Int = 12, _ day: Int) -> String {
    String(format: "2026-%02d-%02d", month, day)
}

/// December days producing from 8:50 to 16:10, with a few minutes of jitter.
private func december(_ days: ClosedRange<Int>) -> [String: ProductionWindow] {
    Dictionary(uniqueKeysWithValues: days.map { day in
        (key(day), ProductionWindow(first: date(day, 8, 50 + day % 3 * 5), last: date(day, 16, day % 4 * 3)))
    })
}

@Test func productionWindowSkipsZeroSamples() {
    let curve = DayCurve(start: date(21, 13), stepSeconds: 60, deciwatts: [0, 0, 12, 0, 30, 0, 0],
                         dailyEnergyWh: 1, totalEnergyWh: 1)
    #expect(curve.productionWindow == ProductionWindow(first: date(21, 13, 2), last: date(21, 13, 4)))
    #expect(ProductionWindow(samples: curve.samples) == curve.productionWindow)
}

@Test func productionWindowIsNilWithoutPower() {
    let curve = DayCurve(start: date(21, 13), stepSeconds: 60, deciwatts: [0, 0], dailyEnergyWh: 0, totalEnergyWh: 1)
    #expect(curve.productionWindow == nil)
}

/// The outage of 2026-12-21: power only from 14:57 to 15:57.
@Test func lateStartIsIncomplete() {
    var windows = december(10...25)
    windows[key(21)] = ProductionWindow(first: date(21, 14, 57), last: date(21, 15, 57))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin) == [key(21)])
}

@Test func earlyEndIsIncomplete() {
    var windows = december(10...25)
    windows[key(18)] = ProductionWindow(first: date(18, 8, 55), last: date(18, 12, 30))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin) == [key(18)])
}

@Test func darkAfternoonWithinToleranceIsComplete() {
    var windows = december(10...25)
    windows[key(18)] = ProductionWindow(first: date(18, 9, 30), last: date(18, 15, 0))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin).isEmpty)
}

@Test func todayIsOnlyCheckedForLateStart() {
    var windows = december(10...25)
    windows[key(26)] = ProductionWindow(first: date(26, 8, 55), last: date(26, 10, 0))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin).isEmpty)

    windows[key(26)] = ProductionWindow(first: date(26, 12, 0), last: date(26, 12, 30))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin) == [key(26)])
}

@Test func fewReferencesAreNotJudged() {
    var windows = december(10...12)
    windows[key(13)] = ProductionWindow(first: date(13, 14, 0), last: date(13, 15, 0))
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(26), calendar: berlin).isEmpty)
}

/// Clocks went forward on 2026-03-29; production at 7:30 standard time now starts at 8:30 local time.
@Test func daylightSavingSwitchIsNoShift() {
    let windows = Dictionary(uniqueKeysWithValues: (22...31).map { day in
        let shift = day >= 29 ? 1 : 0
        return (key(month: 3, day), ProductionWindow(first: date(month: 3, day, 7 + shift, 30),
                                                     last: date(month: 3, day, 17 + shift, 45)))
    })
    #expect(ProductionWindow.incompleteDays(in: windows, today: key(month: 4, 1), tolerance: .seconds(30 * 60),
                                            calendar: berlin).isEmpty)
}
