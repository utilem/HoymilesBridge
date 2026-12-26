import Foundation
import Testing
@testable import HAPKit

private func temporaryStorage() -> HAPStorage {
    HAPStorage(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "HAPStorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: "accessory.json"))
}

private func cleanUp(_ storage: HAPStorage) {
    try? FileManager.default.removeItem(at: storage.fileURL.deletingLastPathComponent())
}

@Test func loadReturnsNilWithoutFile() throws {
    let storage = temporaryStorage()
    #expect(try storage.load() == nil)
}

@Test func saveAndLoadRoundTrip() throws {
    let storage = temporaryStorage()
    defer { cleanUp(storage) }

    let pairing = Pairing(identifier: "controller-1", publicKey: Array(repeating: 7, count: 32), isAdmin: true)
    let original = HAPAccessoryState(
        identity: .generate(),
        setupCode: try #require(SetupCode("031-45-154")),
        pairings: [pairing.identifier: pairing],
        configurationNumber: 5
    )
    try storage.save(original)
    let loaded = try #require(try storage.load())

    #expect(loaded.identity.deviceID == original.identity.deviceID)
    #expect(loaded.identity.publicKey == original.identity.publicKey)
    #expect(loaded.setupCode == original.setupCode)
    #expect(loaded.pairings == original.pairings)
    #expect(loaded.configurationNumber == 5)
}

/// A changed database bumps `c#` exactly once, also across a save and reload.
@Test func adoptingAChangedDatabaseIncrementsConfigurationNumber() throws {
    let storage = temporaryStorage()
    defer { cleanUp(storage) }
    let lightOnly = HAPAccessoryDatabase.lightSensor(
        name: "PV", manufacturer: "Hoymiles", model: "HMS", serialNumber: "1", firmwareRevision: "1.0"
    )
    let withFaultSensor = HAPAccessoryDatabase.lightSensor(
        name: "PV", manufacturer: "Hoymiles", model: "HMS", serialNumber: "1", firmwareRevision: "1.0",
        faultSensorName: "Recording"
    )

    var state = try storage.loadOrCreate()
    #expect(state.adopt(lightOnly))
    #expect(state.configurationNumber == 2)
    try storage.save(state)

    state = try #require(try storage.load())
    #expect(!state.adopt(lightOnly))
    #expect(state.configurationNumber == 2)
    #expect(state.adopt(withFaultSensor))
    #expect(state.configurationNumber == 3)
}

@Test func fileIsOnlyReadableByOwner() throws {
    let storage = temporaryStorage()
    defer { cleanUp(storage) }

    _ = try storage.loadOrCreate()
    let attributes = try FileManager.default.attributesOfItem(atPath: storage.fileURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func loadOrCreateKeepsIdentityAcrossLaunches() throws {
    let storage = temporaryStorage()
    defer { cleanUp(storage) }

    let first = try storage.loadOrCreate()
    let second = try storage.loadOrCreate()
    #expect(first.identity.deviceID == second.identity.deviceID)
    #expect(first.identity.publicKey == second.identity.publicKey)
    #expect(first.setupCode == second.setupCode)
    #expect(second.pairings.isEmpty)
}

@Test func invalidPairingIsRejected() throws {
    let storage = temporaryStorage()
    defer { cleanUp(storage) }

    let pairing = Pairing(identifier: "short", publicKey: [1, 2, 3], isAdmin: true)
    let state = HAPAccessoryState(
        identity: .generate(), setupCode: .random(), pairings: [pairing.identifier: pairing]
    )
    try storage.save(state)
    #expect(throws: HAPStorageError.invalidPairing("short")) { try storage.load() }
}

@Test func defaultURLUsesApplicationName() {
    let storage = HAPStorage(applicationName: "SomeBridge")
    #expect(storage.fileURL.lastPathComponent == "accessory.json")
    #expect(storage.fileURL.deletingLastPathComponent().lastPathComponent == "SomeBridge")
    #expect(storage.fileURL.deletingLastPathComponent().deletingLastPathComponent().path()
        == URL.applicationSupportDirectory.path())
}
