import Foundation

/// HAP accessory categories (HAP specification, table 12-3). Only used for the icon in the Home app.
public enum HAPCategory: Int, Sendable {
    case other = 1
    case bridge = 2
    case sensor = 10
}

/// Describes how the accessory is advertised via Bonjour as `_hap._tcp`.
/// Pure value type: the TXT record is derived from the current `HAPAccessoryState`.
public struct HAPAdvertisement: Sendable, Equatable {
    public static let serviceType = "_hap._tcp"

    /// Service name shown in the Home app during setup.
    public var name: String
    /// Model name (`md`).
    public var model: String
    public var category: HAPCategory

    public init(name: String, model: String, category: HAPCategory = .sensor) {
        self.name = name
        self.model = model
        self.category = category
    }

    /// TXT record entries as required by the HAP specification (section 6.4).
    public func txtRecord(for state: HAPAccessoryState) -> [String: String] {
        [
            "c#": String(state.configurationNumber),
            "ff": "0",
            "id": state.identity.deviceID,
            "md": model,
            "pv": "1.1",
            "s#": "1",
            // Status flag 1 = not paired; iOS only offers unpaired accessories for setup.
            "sf": state.isPaired ? "0" : "1",
            "ci": String(category.rawValue),
        ]
    }
}
