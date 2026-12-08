import CryptoKit
import Foundation

/// Symmetric keys for the encrypted HAP connection that follows a successful Pair Verify.
public struct SessionKeys: Sendable {
    /// Accessory encrypts outgoing frames with this key ("Control-Read-Encryption-Key").
    public let accessoryToController: SymmetricKey
    /// Accessory decrypts incoming frames with this key ("Control-Write-Encryption-Key").
    public let controllerToAccessory: SymmetricKey

    init(sharedSecret: [UInt8]) {
        accessoryToController = hkdfSHA512(key: sharedSecret, salt: "Control-Salt", info: "Control-Read-Encryption-Key")
        controllerToAccessory = hkdfSHA512(key: sharedSecret, salt: "Control-Salt", info: "Control-Write-Encryption-Key")
    }
}

/// Result of handling one Pair Verify request.
public struct PairVerifyStep: Sendable {
    /// TLV8 body to send back with `Content-Type: application/pairing+tlv8`.
    public let response: TLV8
    /// The verified controller and the keys for the encrypted connection, set after M4.
    public let verified: (pairing: Pairing, keys: SessionKeys)?
    /// `true` once the session reached M4 or failed.
    public let isFinished: Bool
}

/// Accessory side of HAP Pair Verify (`POST /pair-verify`), messages M1 to M4.
///
/// Runs at the start of every connection from an already paired controller:
///
///     M1 → M2  iOS sends its ephemeral X25519 key, accessory replies with its own
///              key plus an encrypted, Ed25519-signed proof of its identity
///     M3 → M4  iOS sends its encrypted, signed proof; accessory checks it against the stored pairing
public struct PairVerifySession: Sendable {
    private enum Stage: Sendable {
        case awaitingStart
        case awaitingFinish(sharedSecret: [UInt8], accessoryPublicKey: [UInt8], controllerPublicKey: [UInt8])
        case finished
    }

    private let identity: AccessoryIdentity
    private var stage: Stage = .awaitingStart

    public init(identity: AccessoryIdentity) {
        self.identity = identity
    }

    /// - Parameter lookup: Returns the stored pairing for a controller pairing ID, or `nil` if unknown.
    public mutating func handle(_ request: TLV8, lookup: (String) -> Pairing?) -> PairVerifyStep {
        let state = request.byte(.state) ?? 0
        switch (state, stage) {
        case (1, .awaitingStart):
            return start(request)
        case let (3, .awaitingFinish(sharedSecret, accessoryPublicKey, controllerPublicKey)):
            return finish(
                request, sharedSecret: sharedSecret,
                accessoryPublicKey: accessoryPublicKey, controllerPublicKey: controllerPublicKey, lookup: lookup
            )
        default:
            return fail(state: state &+ 1, .unknown)
        }
    }

    // MARK: - Steps

    private mutating func start(_ request: TLV8) -> PairVerifyStep {
        guard let controllerPublicKey = request[.publicKey],
              let controllerKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: controllerPublicKey)
        else {
            return fail(state: 2, .unknown)
        }

        let ephemeralKey = Curve25519.KeyAgreement.PrivateKey()
        guard let shared = try? ephemeralKey.sharedSecretFromKeyAgreement(with: controllerKey) else {
            return fail(state: 2, .unknown)
        }
        let sharedSecret = shared.withUnsafeBytes { Array($0) }
        let accessoryPublicKey = Array(ephemeralKey.publicKey.rawRepresentation)

        // Sign AccessoryCurvePK | accessory pairing ID | iOSDeviceCurvePK with the long-term key.
        let accessoryID = Array(identity.deviceID.utf8)
        guard let signature = try? identity.signingKey.signature(for: accessoryPublicKey + accessoryID + controllerPublicKey)
        else {
            return fail(state: 2, .unknown)
        }
        let subTLV = TLV8([(.identifier, accessoryID), (.signature, Array(signature))])

        stage = .awaitingFinish(
            sharedSecret: sharedSecret, accessoryPublicKey: accessoryPublicKey, controllerPublicKey: controllerPublicKey
        )
        let response = TLV8([
            (.state, [2]),
            (.publicKey, accessoryPublicKey),
            (.encryptedData, sealHAP(subTLV.encoded, key: Self.encryptionKey(sharedSecret), nonce: "PV-Msg02")),
        ])
        return PairVerifyStep(response: response, verified: nil, isFinished: false)
    }

    private mutating func finish(
        _ request: TLV8,
        sharedSecret: [UInt8],
        accessoryPublicKey: [UInt8],
        controllerPublicKey: [UInt8],
        lookup: (String) -> Pairing?
    ) -> PairVerifyStep {
        guard let encrypted = request[.encryptedData],
              let plaintext = openHAP(encrypted, key: Self.encryptionKey(sharedSecret), nonce: "PV-Msg03"),
              let subTLV = try? TLV8(decoding: plaintext),
              let identifier = subTLV[.identifier],
              let controllerID = String(bytes: identifier, encoding: .utf8),
              let signature = subTLV[.signature],
              let pairing = lookup(controllerID),
              let controllerLTPK = try? Curve25519.Signing.PublicKey(rawRepresentation: pairing.publicKey),
              controllerLTPK.isValidSignature(signature, for: controllerPublicKey + identifier + accessoryPublicKey)
        else {
            return fail(state: 4, .authentication)
        }

        stage = .finished
        return PairVerifyStep(
            response: TLV8([(.state, [4])]),
            verified: (pairing, SessionKeys(sharedSecret: sharedSecret)),
            isFinished: true
        )
    }

    // MARK: - Helpers

    private static func encryptionKey(_ sharedSecret: [UInt8]) -> SymmetricKey {
        hkdfSHA512(key: sharedSecret, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
    }

    private mutating func fail(state: UInt8, _ code: TLVErrorCode) -> PairVerifyStep {
        stage = .finished
        return PairVerifyStep(response: .pairingError(state: state, code), verified: nil, isFinished: true)
    }
}
