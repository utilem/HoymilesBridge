import Foundation
import SwiftData

extension ModelContext {
    /// Inserts or updates the record for the curve's day. A shorter curve never
    /// replaces a longer one. Saving is left to the caller.
    ///
    /// The day is taken from the last sample rather than `absoluteStart`, so it
    /// stays correct even if the DTU starts the curve at midnight of another
    /// time zone.
    @discardableResult
    public func upsert(_ curve: DayCurve, calendar: Calendar = .current, now: Date = .now) throws -> DayRecord {
        let day = DayRecord.dayKey(for: curve.end, calendar: calendar)
        let record: DayRecord
        if let existing = try dayRecord(for: day) {
            record = existing
        } else {
            record = DayRecord(day: day)
            insert(record)
        }
        if curve.deciwatts.count >= record.sampleCount {
            record.apply(curve, updatedAt: now)
        }
        return record
    }

    /// The record for `day`; duplicates are deleted, keeping the preferred one.
    public func dayRecord(for day: String) throws -> DayRecord? {
        let records = try fetch(FetchDescriptor<DayRecord>(predicate: #Predicate { $0.day == day }))
        return mergeDuplicates(records)
    }

    /// Merges duplicates of all days, e.g. after a CloudKit import.
    /// Returns the number of deleted records.
    @discardableResult
    public func deduplicateDayRecords() throws -> Int {
        let groups = Dictionary(grouping: try fetch(FetchDescriptor<DayRecord>()), by: \.day)
        var deleted = 0
        for records in groups.values where records.count > 1 {
            mergeDuplicates(records)
            deleted += records.count - 1
        }
        return deleted
    }

    @discardableResult
    private func mergeDuplicates(_ records: [DayRecord]) -> DayRecord? {
        guard let survivor = records.max(by: { $1.isPreferred(over: $0) }) else { return nil }
        for record in records where record !== survivor {
            delete(record)
        }
        return survivor
    }
}
