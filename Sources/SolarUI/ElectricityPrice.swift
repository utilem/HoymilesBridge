import Foundation

/// Grid electricity price per kWh in the local currency, for the savings estimate. Stored locally
/// (also readable via `@AppStorage(ElectricityPrice.key)`) and in iCloud key-value storage, the
/// same store as `PlantLocation`, so every device knows it.
public enum ElectricityPrice {
    public static let key = "electricityPrice"

    /// The local value wins; iCloud fills it in on devices where it was never entered.
    public static var stored: Double? {
        let local = UserDefaults.standard.double(forKey: key)
        if local > 0 { return local }
        let cloud = NSUbiquitousKeyValueStore.default.double(forKey: key)
        return cloud > 0 ? cloud : nil
    }

    /// Saves the price locally and in iCloud; `nil` or 0 removes it.
    public static func store(_ price: Double?) {
        let defaults = UserDefaults.standard
        let cloud = NSUbiquitousKeyValueStore.default
        if let price, price > 0 {
            defaults.set(price, forKey: key)
            cloud.set(price, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
            cloud.removeObject(forKey: key)
        }
        cloud.synchronize()
    }
}
