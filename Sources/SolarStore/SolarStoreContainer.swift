import Foundation
import SwiftData

/// Shared location of the `DayRecord` store: the App Group container, synced via CloudKit.
public enum SolarStoreContainer {
    /// `BUNDLE_ID_PREFIX` of the Xcode project, exposed via each target's Info.plist.
    private static let identifierPrefix =
        Bundle.main.object(forInfoDictionaryKey: "SolarStoreIdentifierPrefix") as? String ?? "com.example"

    public static let appGroupIdentifier = "group.\(identifierPrefix).HoymilesBridge"
    public static let cloudKitContainerIdentifier = "iCloud.\(identifierPrefix).HoymilesBridge"

    public enum Error: Swift.Error {
        case appGroupUnavailable
    }

    /// `SolarStore.store` inside the App Group container.
    public static func storeURL() throws -> URL {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw Error.appGroupUnavailable
        }
        let directory = group.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "SolarStore.store")
    }

    /// Opens the shared store. Only the process owning the data should sync, not e.g. a widget.
    public static func make(syncsWithCloudKit: Bool) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            url: try storeURL(),
            cloudKitDatabase: syncsWithCloudKit ? .private(cloudKitContainerIdentifier) : .none
        )
        return try ModelContainer(for: DayRecord.self, configurations: configuration)
    }
}
