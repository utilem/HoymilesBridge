import Foundation

/// Everyday equivalents of an amount of solar energy. All factors are rough averages, to be shown
/// as approximations; review them once a year, the CO₂ factor in particular.
public struct EnergyEquivalents: Sendable, Equatable {
    /// Umweltbundesamt, German electricity mix 2025 (2024: 0.353).
    public static let co2KilogramsPerKWh = 0.344
    /// CO₂ a tree binds per year; a common approximation, sources vary.
    public static let treeCO2KilogramsPerYear = 12.5
    public static let electricCarKWhPer100Kilometres = 17.0
    /// One smartphone charge including charging losses.
    public static let phoneChargeKWh = 0.015
    /// One washing machine cycle at 40 °C.
    public static let washingCycleKWh = 0.9
    public static let twoPersonHouseholdKWhPerYear = 2500.0
    /// Boiling one litre of water in a kettle.
    public static let kettleLitreKWh = 0.11

    public var kWh: Double

    public init(kWh: Double) {
        self.kWh = kWh
    }

    public var co2Kilograms: Double { kWh * Self.co2KilogramsPerKWh }
    /// Trees that would need a year to bind the same CO₂.
    public var treeYears: Double { co2Kilograms / Self.treeCO2KilogramsPerYear }
    public var electricCarKilometres: Double { kWh / Self.electricCarKWhPer100Kilometres * 100 }
    public var phoneCharges: Double { kWh / Self.phoneChargeKWh }
    public var washingCycles: Double { kWh / Self.washingCycleKWh }
    public var kettleLitres: Double { kWh / Self.kettleLitreKWh }
    /// Fraction of a two-person household's annual consumption, e.g. 0.26.
    public var householdShare: Double { kWh / Self.twoPersonHouseholdKWhPerYear }

    /// Money saved when every kWh replaces grid electricity, e.g. with a meter that runs backwards.
    public func savings(pricePerKWh: Double) -> Double {
        kWh * pricePerKWh
    }
}
