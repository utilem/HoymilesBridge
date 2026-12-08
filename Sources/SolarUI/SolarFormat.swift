import Foundation

/// Number formatting shared by the apps.
public enum SolarFormat {
    /// `value` with a fixed number of fraction digits followed by `unit`, e.g. `1.23 kWh`.
    public static func format(_ value: Double, digits: Int, unit: String) -> String {
        "\(value.formatted(.number.precision(.fractionLength(digits)))) \(unit)"
    }
}
