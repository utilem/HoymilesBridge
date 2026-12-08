import Foundation
import Testing
@testable import HAPKit

/// Splits a serialized HTTP response into status code and body.
private func parseResponse(_ bytes: [UInt8]) throws -> (status: Int, body: [UInt8]) {
    let separator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
    let headerEnd = try #require((0...(bytes.count - 4)).first { Array(bytes[$0..<($0 + 4)]) == separator })
    let head = try #require(String(bytes: bytes[0..<headerEnd], encoding: .utf8))
    let status = try #require(Int(head.split(separator: " ")[1]))
    return (status, Array(bytes[(headerEnd + 4)...]))
}

private func post(_ path: String, _ tlv: TLV8) -> [UInt8] {
    let body = tlv.encoded
    let head = "POST \(path) HTTP/1.1\r\nHost: bridge\r\nContent-Type: application/pairing+tlv8\r\nContent-Length: \(body.count)\r\n\r\n"
    return Array(head.utf8) + body
}

private func makeState(pairings: [Pairing] = []) throws -> HAPAccessoryState {
    HAPAccessoryState(
        identity: .generate(),
        setupCode: try #require(SetupCode("031-45-154")),
        pairings: Dictionary(uniqueKeysWithValues: pairings.map { ($0.identifier, $0) })
    )
}

@Test func connectionRequiresAuthorizationBeforeVerify() throws {
    var state = try makeState()
    var connection = HAPConnection()
    let output = connection.receive(Array("GET /accessories HTTP/1.1\r\n\r\n".utf8), state: &state)
    #expect(try parseResponse(output.bytes).status == 470)
    #expect(!output.close)
}

@Test func connectionRejectsMalformedRequest() throws {
    var state = try makeState()
    var connection = HAPConnection()
    let output = connection.receive(Array("NONSENSE\r\n\r\n".utf8), state: &state)
    #expect(try parseResponse(output.bytes).status == 400)
    #expect(output.close)
}

@Test func pairSetupIsUnavailableWhenPaired() throws {
    var state = try makeState(pairings: [VerifyController().pairing])
    var connection = HAPConnection()
    let output = connection.receive(post("/pair-setup", TLV8([(.state, [1]), (.method, [0])])), state: &state)
    let reply = try TLV8(decoding: try parseResponse(output.bytes).body)
    #expect(reply.byte(.error) == TLVErrorCode.unavailable.rawValue)
}

@Test func pairSetupAllowsOnlyOneConnectionAtATime() throws {
    var state = try makeState()
    var first = HAPConnection()
    var second = HAPConnection()
    let m1 = post("/pair-setup", TLV8([(.state, [1]), (.method, [0])]))

    let reply1 = try TLV8(decoding: try parseResponse(first.receive(m1, state: &state).bytes).body)
    #expect(reply1.byte(.state) == 2)
    #expect(reply1[.salt] != nil)

    let reply2 = try TLV8(decoding: try parseResponse(second.receive(m1, state: &state).bytes).body)
    #expect(reply2.byte(.error) == TLVErrorCode.busy.rawValue)

    // Once the first connection is gone, the second may start.
    state.connectionClosed(first.id)
    let reply3 = try TLV8(decoding: try parseResponse(second.receive(m1, state: &state).bytes).body)
    #expect(reply3.byte(.state) == 2)
}

@Test func pairVerifySwitchesToEncryptedChannel() throws {
    let controller = VerifyController()
    var state = try makeState(pairings: [controller.pairing])
    var connection = HAPConnection()

    // M1 → M2 (plain text)
    let m2Output = connection.receive(post("/pair-verify", TLV8([(.state, [1]), (.publicKey, controller.publicKey)])), state: &state)
    let m2 = try TLV8(decoding: try parseResponse(m2Output.bytes).body)
    let accessoryPublicKey = try #require(m2[.publicKey])

    // M3 → M4, the M4 response itself is still plain text.
    let m3 = try controller.finishRequest(accessoryPublicKey: accessoryPublicKey)
    let m4Output = connection.receive(post("/pair-verify", m3), state: &state)
    #expect(try TLV8(decoding: try parseResponse(m4Output.bytes).body) == TLV8([(.state, [4])]))
    #expect(connection.isVerified)
    #expect(connection.controller == controller.pairing)

    // From now on both directions are encrypted.
    let keys = SessionKeys(sharedSecret: try controller.sharedSecret(with: accessoryPublicKey))
    var controllerChannel = SecureChannel(sendKey: keys.controllerToAccessory, receiveKey: keys.accessoryToController)
    let request = controllerChannel.encrypt(Array("GET /accessories HTTP/1.1\r\n\r\n".utf8))
    let output = connection.receive(request, state: &state)
    let response = try parseResponse(try controllerChannel.decrypt(output.bytes))
    #expect(response.status == 200)
    #expect(response.body == state.database.json())

    // Plain-text bytes on a verified connection fail authentication and close it.
    #expect(connection.receive(Array("GET / HTTP/1.1\r\n\r\n".utf8), state: &state).close)
}

@Test func eventsAreSentOnlyForSubscribedCharacteristics() throws {
    let controller = VerifyController()
    var state = try makeState(pairings: [controller.pairing])
    state.database = .lightSensor(name: "PV", manufacturer: "Hoymiles", model: "HMS", serialNumber: "1", firmwareRevision: "1.0")
    var connection = HAPConnection()
    let lux = HAPAccessoryDatabase.lightLevelID

    // Unverified connections never get events.
    #expect(connection.event([lux: .float(100)]).isEmpty)

    let m2Output = connection.receive(post("/pair-verify", TLV8([(.state, [1]), (.publicKey, controller.publicKey)])), state: &state)
    let accessoryPublicKey = try #require(try TLV8(decoding: try parseResponse(m2Output.bytes).body)[.publicKey])
    _ = connection.receive(post("/pair-verify", try controller.finishRequest(accessoryPublicKey: accessoryPublicKey)), state: &state)
    let keys = SessionKeys(sharedSecret: try controller.sharedSecret(with: accessoryPublicKey))
    var controllerChannel = SecureChannel(sendKey: keys.controllerToAccessory, receiveKey: keys.accessoryToController)

    #expect(connection.event([lux: .float(100)]).isEmpty)

    let body = #"{"characteristics":[{"aid":1,"iid":11,"ev":true}]}"#
    let put = "PUT /characteristics HTTP/1.1\r\nContent-Type: application/hap+json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    let putOutput = connection.receive(controllerChannel.encrypt(Array(put.utf8)), state: &state)
    #expect(try parseResponse(try controllerChannel.decrypt(putOutput.bytes)).status == 204)

    let other = HAPCharacteristicID(aid: 1, iid: 3)
    let event = try controllerChannel.decrypt(connection.event([lux: .float(123.5), other: .string("x")]))
    let text = try #require(String(bytes: event, encoding: .utf8))
    #expect(text.hasPrefix("EVENT/1.0 200 OK\r\n"))
    // JSONEncoder does not guarantee key order, so compare the parsed body.
    let json = try #require(try JSONSerialization.jsonObject(with: Data(try parseResponse(event).body)) as? [String: [[String: Double]]])
    #expect(json == ["characteristics": [["aid": 1, "iid": 11, "value": 123.5]]])
}
