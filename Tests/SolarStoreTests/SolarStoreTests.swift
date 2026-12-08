import Foundation
import HoymilesKit
import SwiftData
import Testing
@testable import SolarStore

private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}()

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
}

private func curve(day: Int, _ deciwatts: [UInt16], energy: Int = 100) -> DayCurve {
    DayCurve(start: date(day, 8), stepSeconds: 60, deciwatts: deciwatts, dailyEnergyWh: energy, totalEnergyWh: 50_000)
}

/// Keeps the container alive for the lifetime of the context.
private struct TestStore {
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        container = try ModelContainer(
            for: DayRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
    }

    func allRecords() throws -> [DayRecord] {
        try context.fetch(FetchDescriptor<DayRecord>(sortBy: [SortDescriptor(\.day)]))
    }
}

// MARK: - DayCurve

@Test func curveEncodingIsUInt16LittleEndian() {
    let values: [UInt16] = [0, 1, 255, 256, 65_535]
    let data = DayCurve.encode(values)
    #expect(Array(data) == [0, 0, 1, 0, 255, 0, 0, 1, 255, 255])
    #expect(DayCurve.decode(data) == values)
}

@Test func curveDecodingIgnoresTrailingByte() {
    #expect(DayCurve.decode(Data([0x10, 0x27, 0x05])) == [10_000])
    #expect(DayCurve.decode(Data()) == [])
}

@Test func curveFromHistPower() {
    var hist = HistPower()
    hist.absoluteStart = 1_795_939_200
    hist.stepTime = 60
    hist.powerArrayRaw = [0, -5, 1234, 70_000]
    hist.dailyEnergy = 812
    hist.totalEnergy = 123_456

    let curve = DayCurve(hist)
    #expect(curve.start == Date(timeIntervalSince1970: 1_795_939_200))
    #expect(curve.deciwatts == [0, 0, 1234, 65_535])
    #expect(curve.dailyEnergyWh == 812)
    #expect(curve.totalEnergyWh == 123_456)
    #expect(curve.peakDeciwatts == 65_535)
    #expect(curve.end == Date(timeIntervalSince1970: 1_795_939_200 + 180))
    #expect(curve.samples[2] == DayCurve.Sample(date: Date(timeIntervalSince1970: 1_795_939_320), power: 123.4))
}

@Test func emptyCurveEndsAtStart() {
    let empty = curve(day: 29, [])
    #expect(empty.end == empty.start)
    #expect(empty.peakDeciwatts == 0)
}

// MARK: - Day key

@Test func dayKeyUsesCalendarTimeZone() {
    let lateEvening = Date(timeIntervalSince1970: 1_795_908_600) // 2026-11-28 23:30 UTC
    #expect(DayRecord.dayKey(for: lateEvening, calendar: berlin) == "2026-11-29")
}

@Test func upsertUsesDayOfLastSample() throws {
    let store = try TestStore()
    // Starts at 17:00 the previous day, like a curve aligned to midnight UTC+8.
    let shifted = DayCurve(start: date(28, 17), stepSeconds: 3600, deciwatts: Array(repeating: 0, count: 20),
                           dailyEnergyWh: 0, totalEnergyWh: 0)
    let record = try store.context.upsert(shifted, calendar: berlin)
    #expect(record.day == "2026-11-29")
}

// MARK: - Upsert & dedupe

@Test func upsertInsertsThenUpdates() throws {
    let store = try TestStore()
    try store.context.upsert(curve(day: 29, [10, 20, 30], energy: 5), calendar: berlin, now: date(29, 8, 3))
    let record = try store.context.upsert(curve(day: 29, [10, 20, 30, 450, 40], energy: 9),
                                          calendar: berlin, now: date(29, 8, 5))

    let records = try store.allRecords()
    #expect(records.count == 1)
    #expect(record.day == "2026-11-29")
    #expect(record.sampleCount == 5)
    #expect(record.dailyEnergyWh == 9)
    #expect(record.peakPowerDeciwatts == 450)
    #expect(record.updatedAt == date(29, 8, 5))
    #expect(record.curve == curve(day: 29, [10, 20, 30, 450, 40], energy: 9))
}

@Test func upsertKeepsLongerCurve() throws {
    let store = try TestStore()
    try store.context.upsert(curve(day: 29, [1, 2, 3, 4, 5]), calendar: berlin, now: date(29, 9))
    let record = try store.context.upsert(curve(day: 29, [9, 9]), calendar: berlin, now: date(29, 10))

    #expect(record.sampleCount == 5)
    #expect(record.updatedAt == date(29, 9))
}

@Test func upsertSeparatesDays() throws {
    let store = try TestStore()
    try store.context.upsert(curve(day: 28, [1]), calendar: berlin)
    try store.context.upsert(curve(day: 29, [2]), calendar: berlin)
    #expect(try store.allRecords().map(\.day) == ["2026-11-28", "2026-11-29"])
}

@Test func deduplicateKeepsLongerThenNewerRecord() throws {
    let store = try TestStore()
    func insert(_ day: String, samples: Int, updatedAt: Date) {
        let record = DayRecord(day: day)
        record.apply(curve(day: 29, Array(repeating: 1, count: samples)), updatedAt: updatedAt)
        store.context.insert(record)
    }
    insert("2026-11-29", samples: 3, updatedAt: date(29, 12))
    insert("2026-11-29", samples: 7, updatedAt: date(29, 9))
    insert("2026-11-29", samples: 7, updatedAt: date(29, 10))
    insert("2026-11-28", samples: 2, updatedAt: date(28, 10))

    #expect(try store.context.deduplicateDayRecords() == 2)

    let records = try store.allRecords()
    #expect(records.map(\.day) == ["2026-11-28", "2026-11-29"])
    #expect(records[1].sampleCount == 7)
    #expect(records[1].updatedAt == date(29, 10))
}

// MARK: - Aggregation

@Test func aggregatesByMonthAndYear() {
    let days = [
        PeriodYield(period: "2026-11-29", energyWh: 800, peakDeciwatts: 6000, days: 1),
        PeriodYield(period: "2025-12-31", energyWh: 100, peakDeciwatts: 900, days: 1),
        PeriodYield(period: "2026-11-01", energyWh: 1200, peakDeciwatts: 7100, days: 1),
        PeriodYield(period: "2026-10-15", energyWh: 2000, peakDeciwatts: 5000, days: 1),
    ]

    #expect(days.aggregated(by: .month) == [
        PeriodYield(period: "2025-12", energyWh: 100, peakDeciwatts: 900, days: 1),
        PeriodYield(period: "2026-10", energyWh: 2000, peakDeciwatts: 5000, days: 1),
        PeriodYield(period: "2026-11", energyWh: 2000, peakDeciwatts: 7100, days: 2),
    ])
    #expect(days.aggregated(by: .month).aggregated(by: .year) == [
        PeriodYield(period: "2025", energyWh: 100, peakDeciwatts: 900, days: 1),
        PeriodYield(period: "2026", energyWh: 4000, peakDeciwatts: 7100, days: 3),
    ])
}

@Test func recordSummaryFeedsAggregation() {
    let record = DayRecord(day: "2026-11-29")
    record.apply(curve(day: 29, [100, 4321], energy: 640), updatedAt: .now)
    #expect(record.summary == PeriodYield(period: "2026-11-29", energyWh: 640, peakDeciwatts: 4321, days: 1))
    #expect(record.summary.energyKWh == 0.64)
    #expect(record.summary.peakPower == 432.1)
}

@Test func liveSnapshotRoundTripsThroughFrame() throws {
    let samples = [
        DayCurve.Sample(date: date(30, 12, 0), power: 41.8),
        DayCurve.Sample(date: date(30, 12, 1), power: 0),
        DayCurve.Sample(date: date(30, 12, 1).addingTimeInterval(35), power: 123.4),
    ]
    let snapshot = LiveSnapshot(date: date(30, 12, 2), isOnline: true, power: 123.4, dailyEnergyWh: 250,
                                totalEnergyWh: 668_000, realData: nil, samples: samples)
    #expect(snapshot.ports.isEmpty)
    #expect(snapshot.temperature == nil)
    #expect(snapshot.samples == samples)

    let frame = try snapshot.framed()
    let header = frame.prefix(LiveSnapshot.headerLength)
    let length = try #require(LiveSnapshot.messageLength(header: header))
    #expect(length == frame.count - LiveSnapshot.headerLength)
    #expect(try LiveSnapshot.decode(body: frame.dropFirst(LiveSnapshot.headerLength)) == snapshot)
}

@Test func liveSnapshotRejectsImplausibleLengths() {
    #expect(LiveSnapshot.messageLength(header: Data([0, 0, 0, 0])) == nil)
    #expect(LiveSnapshot.messageLength(header: Data([0xFF, 0, 0, 0])) == nil)
    #expect(LiveSnapshot.messageLength(header: Data([0, 0, 1])) == nil)
    #expect(LiveSnapshot.messageLength(header: Data([0, 0, 1, 0])) == 256)
}
