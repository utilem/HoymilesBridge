import Foundation

/// The DTU address set in SolarBar on the Mac, shared with the iPhone via
/// iCloud key-value storage (same store as `PlantLocation`).
public enum SharedDTUAddress {
    public static let key = "dtuHost"

    public static var value: String? {
        let host = NSUbiquitousKeyValueStore.default.string(forKey: key)?.trimmingCharacters(in: .whitespaces)
        return host?.isEmpty == false ? host : nil
    }

    /// Publishes the address; an empty one removes it.
    public static func publish(_ host: String) {
        let cloud = NSUbiquitousKeyValueStore.default
        let host = host.trimmingCharacters(in: .whitespaces)
        guard cloud.string(forKey: key) != host else { return }
        if host.isEmpty {
            cloud.removeObject(forKey: key)
        } else {
            cloud.set(host, forKey: key)
        }
        cloud.synchronize()
    }
}
