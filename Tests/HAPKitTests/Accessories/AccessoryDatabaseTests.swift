import Foundation
import Testing
@testable import HAPKit

private func makeDatabase() -> HAPAccessoryDatabase {
    .lightSensor(
        name: "Balkonkraftwerk", manufacturer: "Hoymiles", model: "HMS-800W-2T",
        serialNumber: "1234567890", firmwareRevision: "1.0.8"
    )
}

/// Decodes the JSON body into plain dictionaries so the tests check the actual wire format.
private func decode(_ database: HAPAccessoryDatabase) throws -> [[String: Any]] {
    let root = try #require(JSONSerialization.jsonObject(with: Data(database.json())) as? [String: Any])
    return try #require(root["accessories"] as? [[String: Any]])
}

@Test func lightSensorJSONHasExpectedStructure() throws {
    let accessories = try decode(makeDatabase())
    #expect(accessories.count == 1)
    #expect(accessories[0]["aid"] as? Int == 1)

    let services = try #require(accessories[0]["services"] as? [[String: Any]])
    #expect(services.map { $0["type"] as? String } == ["3E", "A2", "84"])
    #expect(services[2]["primary"] as? Bool == true)
    #expect(services[0]["primary"] == nil)

    // Instance IDs must be unique within the accessory.
    let characteristics = services.flatMap { $0["characteristics"] as? [[String: Any]] ?? [] }
    let iids = services.compactMap { $0["iid"] as? Int } + characteristics.compactMap { $0["iid"] as? Int }
    #expect(Set(iids).count == iids.count)
}

@Test func faultSensorIsAnEventingContactSensor() throws {
    let database = HAPAccessoryDatabase.lightSensor(
        name: "Balkonkraftwerk", manufacturer: "Hoymiles", model: "HMS-800W-2T",
        serialNumber: "1234567890", firmwareRevision: "1.0.8", faultSensorName: "Recording"
    )
    let services = try #require(try decode(database)[0]["services"] as? [[String: Any]])
    #expect(services.map { $0["type"] as? String } == ["3E", "A2", "84", "80"])
    let characteristics = services.flatMap { $0["characteristics"] as? [[String: Any]] ?? [] }
    let iids = services.compactMap { $0["iid"] as? Int } + characteristics.compactMap { $0["iid"] as? Int }
    #expect(Set(iids).count == iids.count)

    let contact = try #require(characteristics.first { $0["type"] as? String == "6A" })
    #expect(contact["iid"] as? Int == HAPAccessoryDatabase.faultContactID.iid)
    #expect(contact["format"] as? String == "uint8")
    #expect(contact["perms"] as? [String] == ["pr", "ev"])
    #expect(contact["value"] as? Int == 0)
    #expect(database.characteristic(HAPAccessoryDatabase.faultContactID) != nil)
}

@Test func identifyIsWriteOnlyWithoutValue() throws {
    let services = try #require(try decode(makeDatabase())[0]["services"] as? [[String: Any]])
    let information = try #require(services[0]["characteristics"] as? [[String: Any]])
    let identify = try #require(information.first { $0["type"] as? String == "14" })
    #expect(identify["perms"] as? [String] == ["pw"])
    #expect(identify["format"] as? String == "bool")
    #expect(identify["value"] == nil)
}

@Test func lightLevelHasLuxRangeAndUpdates() throws {
    var database = makeDatabase()
    let updated = database.setValue(HAPAccessoryDatabase.lightLevel(lux: 412.5), for: HAPAccessoryDatabase.lightLevelID)
    let unknown = database.setValue(.float(1), for: HAPCharacteristicID(aid: 1, iid: 99))
    #expect(updated)
    #expect(!unknown)

    let services = try #require(try decode(database)[0]["services"] as? [[String: Any]])
    let sensor = try #require(services[2]["characteristics"] as? [[String: Any]])
    let level = try #require(sensor.first { $0["type"] as? String == "6B" })
    #expect(level["value"] as? Double == 412.5)
    #expect(level["unit"] as? String == "lux")
    #expect(level["minValue"] as? Double == 0.0001)
    #expect(level["maxValue"] as? Double == 100_000)
    #expect(level["perms"] as? [String] == ["pr", "ev"])
}

@Test func luxIsClampedToHAPRange() {
    #expect(HAPAccessoryDatabase.lightLevel(lux: 0) == .float(HAPAccessoryDatabase.minimumLux))
    #expect(HAPAccessoryDatabase.lightLevel(lux: -3) == .float(HAPAccessoryDatabase.minimumLux))
    #expect(HAPAccessoryDatabase.lightLevel(lux: 250_000) == .float(HAPAccessoryDatabase.maximumLux))
}
