import CryptoKit
import Testing
@testable import HAPKit

// MARK: - TLV8

@Test func tlv8EncodesInOrder() {
    let tlv = TLV8([(.state, [1]), (.method, [0])])
    #expect(tlv.encoded == [0x06, 0x01, 0x01, 0x00, 0x01, 0x00])
}

@Test func tlv8FragmentsLongValues() throws {
    let key = (0..<300).map { UInt8(truncatingIfNeeded: $0) }
    let encoded = TLV8([(.publicKey, key), (.state, [2])]).encoded
    #expect(encoded.count == 2 + 255 + 2 + 45 + 3)
    #expect(Array(encoded[0..<2]) == [0x03, 0xFF])
    #expect(Array(encoded[257..<259]) == [0x03, 45])

    let decoded = try TLV8(decoding: encoded)
    #expect(decoded.items.count == 2)
    #expect(decoded[.publicKey] == key)
    #expect(decoded.byte(.state) == 2)
}

@Test func tlv8HandlesEmptyValuesAndSeparators() throws {
    let tlv = TLV8([(.identifier, [0x41]), (.separator, []), (.identifier, [0x42])])
    #expect(tlv.encoded == [0x01, 0x01, 0x41, 0xFF, 0x00, 0x01, 0x01, 0x42])
    #expect(try TLV8(decoding: tlv.encoded) == tlv)
}

@Test func tlv8RejectsTruncatedInput() {
    #expect(throws: TLV8Error.truncated) { try TLV8(decoding: [0x06]) }
    #expect(throws: TLV8Error.truncated) { try TLV8(decoding: [0x06, 0x02, 0x01]) }
}

// MARK: - Setup code

@Test func setupCodeAcceptsBothFormats() {
    #expect(SetupCode("03145154")?.description == "031-45-154")
    #expect(SetupCode("031-45-154")?.description == "031-45-154")
}

@Test func setupCodeRejectsInvalidAndTrivialCodes() {
    #expect(SetupCode("1234567") == nil)
    #expect(SetupCode("1234567a") == nil)
    #expect(SetupCode("123-45-678") == nil)
    #expect(SetupCode("111-11-111") == nil)
}

// MARK: - Pair Setup

/// Plays the iOS controller's side of Pair Setup.
private struct TestController {
    let pairingID = "C0FFEE00-1234-4ABC-9DEF-0123456789AB"
    let signingKey = Curve25519.Signing.PrivateKey()
    let setupCode: String

    /// SRP client: returns A, M1 and the expected session key K.
    func srpProof(salt: [UInt8], serverPublicKey: [UInt8]) -> (publicKey: [UInt8], proof: [UInt8], sessionKey: [UInt8]) {
        let group = SRPGroup.rfc5054_3072
        let n = group.prime, g = group.generator, size = group.byteCount
        let a = BigUInt(bytes: randomBytes(32))
        let paddedA = g.power(a, modulo: n).bytes(count: size)
        let b = BigUInt(bytes: serverPublicKey)

        let x = BigUInt(bytes: sha512(salt, sha512(Array("Pair-Setup:\(setupCode)".utf8))))
        let k = BigUInt(bytes: sha512(n.bytes(count: size), g.bytes(count: size)))
        let u = BigUInt(bytes: sha512(paddedA, serverPublicKey))
        let base = b.subtracting(k.multiplied(by: g.power(x, modulo: n), modulo: n), modulo: n)
        let s = base.power(a + u * x, modulo: n)
        let sessionKey = sha512(s.bytes(count: size))

        let proof = sha512(
            zip(sha512(n.bytes(count: size)), sha512(g.bytes)).map { $0 ^ $1 },
            sha512(Array("Pair-Setup".utf8)),
            salt,
            paddedA,
            serverPublicKey,
            sessionKey
        )
        return (paddedA, proof, sessionKey)
    }

    /// Builds the encrypted M5 payload.
    func exchangeRequest(sessionKey: [UInt8]) throws -> TLV8 {
        let controllerX = hkdfSHA512(
            key: sessionKey, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info"
        )
        let id = Array(pairingID.utf8)
        let ltpk = Array(signingKey.publicKey.rawRepresentation)
        let signature = try signingKey.signature(for: controllerX.bytes + id + ltpk)
        let subTLV = TLV8([(.identifier, id), (.publicKey, ltpk), (.signature, Array(signature))])
        let key = hkdfSHA512(key: sessionKey, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
        return TLV8([(.state, [5]), (.encryptedData, sealHAP(subTLV.encoded, key: key, nonce: "PS-Msg05"))])
    }
}

@Test func pairSetupCompletesWithCorrectCode() throws {
    let identity = AccessoryIdentity.generate()
    var session = PairSetupSession(setupCode: try #require(SetupCode("031-45-154")), identity: identity)
    let controller = TestController(setupCode: "031-45-154")

    // M1 → M2
    let m2 = session.handle(TLV8([(.state, [1]), (.method, [0])])).response
    #expect(m2.byte(.state) == 2)
    let salt = try #require(m2[.salt])
    let serverPublicKey = try #require(m2[.publicKey])
    #expect(salt.count == 16)
    #expect(serverPublicKey.count == 384)

    // M3 → M4
    let srp = controller.srpProof(salt: salt, serverPublicKey: serverPublicKey)
    let m4 = session.handle(TLV8([(.state, [3]), (.publicKey, srp.publicKey), (.proof, srp.proof)])).response
    #expect(m4.byte(.state) == 4)
    #expect(m4[.error] == nil)
    #expect(m4[.proof] == sha512(srp.publicKey, srp.proof, srp.sessionKey))

    // M5 → M6
    let step = session.handle(try controller.exchangeRequest(sessionKey: srp.sessionKey))
    #expect(step.isFinished)
    #expect(step.response.byte(.state) == 6)
    #expect(step.pairing == Pairing(
        identifier: controller.pairingID,
        publicKey: Array(controller.signingKey.publicKey.rawRepresentation),
        isAdmin: true
    ))

    // The controller decrypts M6 and checks the accessory's signature.
    let key = hkdfSHA512(key: srp.sessionKey, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
    let encrypted = try #require(step.response[.encryptedData])
    let reply = try TLV8(decoding: try #require(openHAP(encrypted, key: key, nonce: "PS-Msg06")))
    #expect(reply[.identifier] == Array(identity.deviceID.utf8))
    #expect(reply[.publicKey] == identity.publicKey)

    let accessoryX = hkdfSHA512(
        key: srp.sessionKey, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info"
    )
    let accessoryKey = try Curve25519.Signing.PublicKey(rawRepresentation: identity.publicKey)
    let signedInfo = accessoryX.bytes + Array(identity.deviceID.utf8) + identity.publicKey
    #expect(accessoryKey.isValidSignature(try #require(reply[.signature]), for: signedInfo))
}

@Test func pairSetupRejectsWrongCode() throws {
    var session = PairSetupSession(setupCode: try #require(SetupCode("031-45-154")), identity: .generate())
    let controller = TestController(setupCode: "999-99-998")

    let m2 = session.handle(TLV8([(.state, [1]), (.method, [0])])).response
    let srp = controller.srpProof(salt: try #require(m2[.salt]), serverPublicKey: try #require(m2[.publicKey]))
    let step = session.handle(TLV8([(.state, [3]), (.publicKey, srp.publicKey), (.proof, srp.proof)]))

    #expect(step.isFinished)
    #expect(step.response.byte(.state) == 4)
    #expect(step.response.byte(.error) == TLVErrorCode.authentication.rawValue)
    #expect(step.response[.proof] == nil)
}

@Test func pairSetupRejectsTamperedExchange() throws {
    var session = PairSetupSession(setupCode: try #require(SetupCode("031-45-154")), identity: .generate())
    let controller = TestController(setupCode: "031-45-154")

    let m2 = session.handle(TLV8([(.state, [1]), (.method, [0])])).response
    let srp = controller.srpProof(salt: try #require(m2[.salt]), serverPublicKey: try #require(m2[.publicKey]))
    _ = session.handle(TLV8([(.state, [3]), (.publicKey, srp.publicKey), (.proof, srp.proof)]))

    var encrypted = try #require(try controller.exchangeRequest(sessionKey: srp.sessionKey)[.encryptedData])
    encrypted[0] ^= 0x01
    let step = session.handle(TLV8([(.state, [5]), (.encryptedData, encrypted)]))
    #expect(step.response.byte(.error) == TLVErrorCode.authentication.rawValue)
    #expect(step.pairing == nil)
}

@Test func pairSetupRejectsOutOfOrderMessages() throws {
    var session = PairSetupSession(setupCode: try #require(SetupCode("031-45-154")), identity: .generate())
    let step = session.handle(TLV8([(.state, [3]), (.publicKey, [1]), (.proof, [2])]))
    #expect(step.isFinished)
    #expect(step.response.byte(.state) == 4)
    #expect(step.response.byte(.error) == TLVErrorCode.unknown.rawValue)
}
