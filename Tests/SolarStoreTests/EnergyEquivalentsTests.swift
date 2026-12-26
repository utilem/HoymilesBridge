import Testing
@testable import SolarStore

/// The example from the ideas document: 647.4 kWh.
@Test func equivalentsOfAnExampleYield() {
    let equivalents = EnergyEquivalents(kWh: 647.4)
    #expect(abs(equivalents.co2Kilograms - 222.71) < 0.01)
    #expect(abs(equivalents.treeYears - 17.82) < 0.01)
    #expect(abs(equivalents.electricCarKilometres - 3808.2) < 0.1)
    #expect(abs(equivalents.phoneCharges - 43_160) < 1)
    #expect(abs(equivalents.washingCycles - 719.3) < 0.1)
    #expect(abs(equivalents.kettleLitres - 5885.5) < 0.1)
    #expect(abs(equivalents.householdShare - 0.259) < 0.001)
    #expect(abs(equivalents.savings(pricePerKWh: 0.32) - 207.17) < 0.01)
}
