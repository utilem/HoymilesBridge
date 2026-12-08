import CryptoKit
import Testing
@testable import HAPKit

/// Plays the iOS controller's side of Pair Verify.
struct VerifyController {
    let pairingID = "C0FFEE00-1234-4ABC-9DEF-0123456789AB"
    let signingKey = Curve25519.Signing.PrivateKey()
    let ephemeralKey = Curve25519.KeyAgreement.PrivateKey()

    var pairing: Pairing {
        Pairing(identifier: pairingID, publicKey: Array(signingKey.publicKey.rawRepresentation), isAdmin: true)
    }

    var publicKey: [UInt8] { Array(ephemeralKey.publicKey.rawRepresentation) }

    func sharedSecret(with accessoryPublicKey: [UInt8]) throws -> [UInt8] {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: accessoryPublicKey)
        return try ephemeralKey.sharedSecretFromKeyAgreement(with: key).withUnsafeBytes { Array($0) }
    }

    /// Builds M3. `signer` allows signing with a wrong key to simulate an impostor.
    func finishRequest(accessoryPublicKey: [UInt8], signer: Curve25519.Signing.PrivateKey? = nil) throws -> TLV8 {
        let id = Array(pairingID.utf8)
        let signature = try (signer ?? signingKey).signature(for: publicKey + id + accessoryPublicKey)
        let subTLV = TLV8([(.identifier, id), (.signature, Array(signature))])
        let key = hkdfSHA512(
            key: try sharedSecret(with: accessoryPublicKey),
            salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info"
        )
        return TLV8([(.state, [3]), (.encryptedData, sealHAP(subTLV.encoded, key: key, nonce: "PV-Msg03"))])
    }
}

@Test func pairVerifyCompletesForKnownController() throws {
    let identity = AccessoryIdentity.generate()
    let controller = VerifyController()
    var session = PairVerifySession(identity: identity)
    let lookup: (String) -> Pairing? = { $0 == controller.pairingID ? controller.pairing : nil }

    // M1 → M2
    let m2 = session.handle(TLV8([(.state, [1]), (.publicKey, controller.publicKey)]), lookup: lookup).response
    #expect(m2.byte(.state) == 2)
    let accessoryPublicKey = try #require(m2[.publicKey])
    #expect(accessoryPublicKey.count == 32)

    // The controller decrypts M2 and checks the accessory's signature.
    let sharedSecret = try controller.sharedSecret(with: accessoryPublicKey)
    let key = hkdfSHA512(key: sharedSecret, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
    let encrypted = try #require(m2[.encryptedData])
    let reply = try TLV8(decoding: try #require(openHAP(encrypted, key: key, nonce: "PV-Msg02")))
    #expect(reply[.identifier] == Array(identity.deviceID.utf8))
    let accessoryKey = try Curve25519.Signing.PublicKey(rawRepresentation: identity.publicKey)
    let signedInfo = accessoryPublicKey + Array(identity.deviceID.utf8) + controller.publicKey
    #expect(accessoryKey.isValidSignature(try #require(reply[.signature]), for: signedInfo))

    // M3 → M4
    let step = session.handle(try controller.finishRequest(accessoryPublicKey: accessoryPublicKey), lookup: lookup)
    #expect(step.isFinished)
    #expect(step.response == TLV8([(.state, [4])]))
    let verified = try #require(step.verified)
    #expect(verified.pairing == controller.pairing)

    // Both sides must derive the same connection keys.
    let read = hkdfSHA512(key: sharedSecret, salt: "Control-Salt", info: "Control-Read-Encryption-Key")
    let write = hkdfSHA512(key: sharedSecret, salt: "Control-Salt", info: "Control-Write-Encryption-Key")
    #expect(verified.keys.accessoryToController == read)
    #expect(verified.keys.controllerToAccessory == write)
}

@Test func pairVerifyRejectsUnknownController() throws {
    let controller = VerifyController()
    var session = PairVerifySession(identity: .generate())

    let m2 = session.handle(TLV8([(.state, [1]), (.publicKey, controller.publicKey)]), lookup: { _ in nil }).response
    let m3 = try controller.finishRequest(accessoryPublicKey: try #require(m2[.publicKey]))
    let step = session.handle(m3, lookup: { _ in nil })

    #expect(step.isFinished)
    #expect(step.response.byte(.state) == 4)
    #expect(step.response.byte(.error) == TLVErrorCode.authentication.rawValue)
    #expect(step.verified == nil)
}

@Test func pairVerifyRejectsWrongSignature() throws {
    let controller = VerifyController()
    var session = PairVerifySession(identity: .generate())
    let lookup: (String) -> Pairing? = { _ in controller.pairing }

    let m2 = session.handle(TLV8([(.state, [1]), (.publicKey, controller.publicKey)]), lookup: lookup).response
    let m3 = try controller.finishRequest(
        accessoryPublicKey: try #require(m2[.publicKey]), signer: Curve25519.Signing.PrivateKey()
    )
    let step = session.handle(m3, lookup: lookup)

    #expect(step.response.byte(.error) == TLVErrorCode.authentication.rawValue)
    #expect(step.verified == nil)
}

@Test func pairVerifyRejectsOutOfOrderMessages() {
    var session = PairVerifySession(identity: .generate())
    let step = session.handle(TLV8([(.state, [3]), (.encryptedData, [1, 2, 3])]), lookup: { _ in nil })
    #expect(step.isFinished)
    #expect(step.response.byte(.state) == 4)
    #expect(step.response.byte(.error) == TLVErrorCode.unknown.rawValue)
}
