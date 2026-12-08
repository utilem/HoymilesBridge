import Foundation
import Testing
@testable import HAPKit

private func makeDatabase() -> HAPAccessoryDatabase {
    .lightSensor(
        name: "Balkonkraftwerk", manufacturer: "Hoymiles", model: "HMS-800W-2T",
        serialNumber: "1234567890", firmwareRevision: "1.0.8"
    )
}

private func get(_ query: [String: String], subscriptions: Set<HAPCharacteristicID> = []) -> HTTPResponse {
    HAPCharacteristicsEndpoint.read(
        HTTPRequest(method: "GET", path: "/characteristics", query: query),
        database: makeDatabase(), subscriptions: subscriptions
    )
}

private func put(
    _ json: String, database: inout HAPAccessoryDatabase, subscriptions: inout Set<HAPCharacteristicID>
) -> HTTPResponse {
    HAPCharacteristicsEndpoint.write(
        HTTPRequest(method: "PUT", path: "/characteristics", body: Array(json.utf8)),
        database: &database, subscriptions: &subscriptions
    )
}

private func entries(_ response: HTTPResponse) throws -> [[String: Any]] {
    let root = try #require(JSONSerialization.jsonObject(with: Data(response.body)) as? [String: Any])
    return try #require(root["characteristics"] as? [[String: Any]])
}

@Test func readLightLevelWithMetadata() throws {
    let response = get(["id": "1.11", "meta": "1", "perms": "1", "type": "1", "ev": "1"],
                       subscriptions: [HAPAccessoryDatabase.lightLevelID])
    #expect(response.status == .ok)
    let entry = try #require(try entries(response).first)
    #expect(entry["aid"] as? Int == 1)
    #expect(entry["iid"] as? Int == 11)
    #expect(entry["value"] as? Double == 0.0001)
    #expect(entry["type"] as? String == "6B")
    #expect(entry["format"] as? String == "float")
    #expect(entry["unit"] as? String == "lux")
    #expect(entry["perms"] as? [String] == ["pr", "ev"])
    #expect(entry["ev"] as? Bool == true)
    #expect(entry["status"] == nil)
}

@Test func readWithoutFlagsReturnsOnlyValues() throws {
    let entry = try #require(try entries(get(["id": "1.4"])).first)
    #expect(Set(entry.keys) == ["aid", "iid", "value"])
    #expect(entry["value"] as? String == "HMS-800W-2T")
}

@Test func readPartialFailureIsMultiStatus() throws {
    let response = get(["id": "1.11,1.2,1.99"])
    #expect(response.status == .multiStatus)
    let list = try entries(response)
    #expect(list.map { $0["status"] as? Int } == [0, -70405, -70409])
    #expect(list[0]["value"] != nil)
    #expect(list[1]["value"] == nil)
}

@Test func readRejectsMissingOrMalformedIDs() {
    #expect(get([:]).status == .badRequest)
    #expect(get(["id": "1.11,x"]).status == .badRequest)
    #expect(get(["id": "1"]).status == .badRequest)
}

@Test func writeIdentifyAndSubscribe() {
    var database = makeDatabase()
    var subscriptions: Set<HAPCharacteristicID> = []
    let response = put(
        #"{"characteristics":[{"aid":1,"iid":2,"value":true},{"aid":1,"iid":11,"ev":true}]}"#,
        database: &database, subscriptions: &subscriptions
    )
    #expect(response.status == .noContent)
    #expect(response.body.isEmpty)
    #expect(subscriptions == [HAPAccessoryDatabase.lightLevelID])
    // Identify is a trigger and keeps no value.
    #expect(database.characteristic(HAPCharacteristicID(aid: 1, iid: 2))?.value == nil)

    _ = put(#"{"characteristics":[{"aid":1,"iid":11,"ev":false}]}"#, database: &database, subscriptions: &subscriptions)
    #expect(subscriptions.isEmpty)
}

@Test func writeFailuresReportStatusPerEntry() throws {
    var database = makeDatabase()
    var subscriptions: Set<HAPCharacteristicID> = []
    let json = #"""
    {"characteristics":[
        {"aid":1,"iid":2,"value":1},
        {"aid":1,"iid":11,"value":5.0},
        {"aid":1,"iid":3,"ev":true},
        {"aid":1,"iid":2,"value":"yes"},
        {"aid":2,"iid":2,"value":true}
    ]}
    """#
    let response = put(json, database: &database, subscriptions: &subscriptions)
    #expect(response.status == .multiStatus)
    #expect(try entries(response).map { $0["status"] as? Int } == [0, -70404, -70406, -70410, -70409])
    #expect(database == makeDatabase())
    #expect(subscriptions.isEmpty)
}

@Test func writeRejectsInvalidJSON() {
    var database = makeDatabase()
    var subscriptions: Set<HAPCharacteristicID> = []
    #expect(put("{", database: &database, subscriptions: &subscriptions).status == .badRequest)
}

@Test func writtenValuesAreValidatedAgainstFormatAndRange() {
    let percent = HAPCharacteristic(iid: 1, type: "8", format: .int, perms: [.read, .write], minValue: 0, maxValue: 100)
    #expect(percent.validated(.int(42)) == .int(42))
    #expect(percent.validated(.int(101)) == nil)
    #expect(percent.validated(.float(4.5)) == nil)

    let toggle = HAPCharacteristic(iid: 2, type: "25", format: .bool, perms: [.read, .write])
    #expect(toggle.validated(.int(0)) == .bool(false))
    #expect(toggle.validated(.int(2)) == nil)

    let level = HAPCharacteristic(iid: 3, type: "6B", format: .float, perms: [.read], minValue: 0, maxValue: 10)
    #expect(level.validated(.int(3)) == .float(3))
}
