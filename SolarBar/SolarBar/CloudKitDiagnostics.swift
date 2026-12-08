import CloudKit
import os
import SolarStore

/// Logs which day records actually arrived in CloudKit, independent of the CloudKit Console.
nonisolated enum CloudKitDiagnostics {
    /// Zone used by the SwiftData/Core Data CloudKit mirroring.
    private static let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone")

    static func logDayRecords() async {
        let container = CKContainer(identifier: SolarStoreContainer.cloudKitContainerIdentifier)
        do {
            let status = try await container.accountStatus()
            guard status == .available else {
                Log.bridge.error("CloudKit: iCloud account not available (status \(status.rawValue))")
                return
            }
            // Zone changes since `nil` list every record without needing a queryable index.
            var days: [String] = []
            var token: CKServerChangeToken?
            var moreComing = true
            while moreComing {
                let changes = try await container.privateCloudDatabase.recordZoneChanges(
                    inZoneWith: zoneID, since: token, desiredKeys: ["CD_day"]
                )
                for case .success(let modification) in changes.modificationResultsByID.values
                where modification.record.recordType == "CD_DayRecord" {
                    days.append(modification.record["CD_day"] as? String ?? "?")
                }
                token = changes.changeToken
                moreComing = changes.moreComing
            }
            days.sort()
            Log.bridge.notice(
                "CloudKit: \(days.count) day records, \(days.first ?? "–", privacy: .public) … \(days.last ?? "–", privacy: .public)"
            )
        } catch {
            Log.bridge.error("CloudKit check failed: \(String(describing: error), privacy: .public)")
        }
    }
}
