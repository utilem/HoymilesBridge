import Testing
@testable import HAPKit

private func makeState(pairings: [String: Pairing] = [:], configurationNumber: UInt32 = 1) throws -> HAPAccessoryState {
    HAPAccessoryState(
        identity: AccessoryIdentity(deviceID: "AA:BB:CC:DD:EE:FF", signingKey: .init()),
        setupCode: try #require(SetupCode("031-45-154")),
        pairings: pairings,
        configurationNumber: configurationNumber
    )
}

@Test func txtRecordForUnpairedAccessory() throws {
    let advertisement = HAPAdvertisement(name: "Balkonkraftwerk", model: "HoymilesBridge")
    let txt = advertisement.txtRecord(for: try makeState(configurationNumber: 3))
    #expect(txt == [
        "c#": "3", "ff": "0", "id": "AA:BB:CC:DD:EE:FF", "md": "HoymilesBridge",
        "pv": "1.1", "s#": "1", "sf": "1", "ci": "10",
    ])
}

@Test func txtRecordStatusFlagClearedWhenPaired() throws {
    let pairing = Pairing(identifier: "controller", publicKey: Array(repeating: 1, count: 32), isAdmin: true)
    let advertisement = HAPAdvertisement(name: "Bridge", model: "M", category: .bridge)
    let txt = advertisement.txtRecord(for: try makeState(pairings: ["controller": pairing]))
    #expect(txt["sf"] == "0")
    #expect(txt["ci"] == "2")
}

@Test func configurationNumberIsAtLeastOne() throws {
    #expect(try makeState(configurationNumber: 0).configurationNumber == 1)
}
