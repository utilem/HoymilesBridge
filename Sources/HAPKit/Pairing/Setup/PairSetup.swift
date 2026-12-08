import CryptoKit
import Foundation

/// Result of handling one Pair Setup request.
public struct PairSetupStep: Sendable {
    /// TLV8 body to send back with `Content-Type: application/pairing+tlv8`.
    public let response: TLV8
    /// Set after a successful M5/M6 exchange; the caller must persist it.
    public let pairing: Pairing?
    /// `true` once the session reached M6 or failed, i.e. no further requests are expected.
    public let isFinished: Bool
}

/// Accessory side of HAP Pair Setup (`POST /pair-setup`), messages M1 to M6.
///
/// One session covers one pairing attempt. Accessory-wide rules (only one attempt
/// at a time, already paired, max. 100 failed attempts) live in `PairSetupRules.swift`.
///
///     M1 → M2  SRP start:   iOS sends method, accessory replies salt + B
///     M3 → M4  SRP verify:  iOS sends A + M1, accessory replies M2
///     M5 → M6  Exchange:    both sides send their Ed25519 LTPK, signed and encrypted with K
public struct PairSetupSession: Sendable {
    private enum Stage: Sendable {
        case awaitingStart
        case awaitingProof(SRPServer)
        case awaitingExchange(sessionKey: [UInt8])
        case finished
    }

    private let setupCode: SetupCode
    private let identity: AccessoryIdentity
    private var stage: Stage = .awaitingStart

    public init(setupCode: SetupCode, identity: AccessoryIdentity) {
        self.setupCode = setupCode
        self.identity = identity
    }

    public mutating func handle(_ request: TLV8) -> PairSetupStep {
        let state = request.byte(.state) ?? 0
        switch (state, stage) {
        case (1, .awaitingStart):
            return start(request)
        case (3, .awaitingProof(let srp)):
            return verifyProof(request, srp: srp)
        case (5, .awaitingExchange(let sessionKey)):
            return exchange(request, sessionKey: sessionKey)
        default:
            return fail(state: state &+ 1, .unknown)
        }
    }

    // MARK: - Steps

    private mutating func start(_ request: TLV8) -> PairSetupStep {
        // Method 0 is Pair Setup, 1 is Pair Setup with MFi authentication which we don't support.
        guard request.byte(.method) == 0 else { return fail(state: 2, .unknown) }

        let srp = SRPServer(password: setupCode.description)
        stage = .awaitingProof(srp)
        return step(TLV8([(.state, [2]), (.salt, srp.salt), (.publicKey, srp.publicKey)]))
    }

    private mutating func verifyProof(_ request: TLV8, srp: SRPServer) -> PairSetupStep {
        guard let clientPublicKey = request[.publicKey], let clientProof = request[.proof],
              let (sessionKey, serverProof) = try? srp.verify(clientPublicKey: clientPublicKey, clientProof: clientProof)
        else {
            return fail(state: 4, .authentication)
        }
        stage = .awaitingExchange(sessionKey: sessionKey)
        return step(TLV8([(.state, [4]), (.proof, serverProof)]))
    }

    private mutating func exchange(_ request: TLV8, sessionKey: [UInt8]) -> PairSetupStep {
        let encryptionKey = hkdfSHA512(key: sessionKey, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")

        // M5: decrypt and verify the controller's signature over iOSDeviceX | pairing ID | LTPK.
        guard let encrypted = request[.encryptedData],
              let plaintext = openHAP(encrypted, key: encryptionKey, nonce: "PS-Msg05"),
              let subTLV = try? TLV8(decoding: plaintext),
              let identifier = subTLV[.identifier],
              let controllerID = String(bytes: identifier, encoding: .utf8),
              let controllerLTPK = subTLV[.publicKey],
              let signature = subTLV[.signature],
              let controllerKey = try? Curve25519.Signing.PublicKey(rawRepresentation: controllerLTPK)
        else {
            return fail(state: 6, .authentication)
        }
        let controllerX = hkdfSHA512(
            key: sessionKey, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info"
        )
        guard controllerKey.isValidSignature(signature, for: controllerX.bytes + identifier + controllerLTPK) else {
            return fail(state: 6, .authentication)
        }

        // M6: sign AccessoryX | accessory pairing ID | AccessoryLTPK and send it back encrypted.
        let accessoryX = hkdfSHA512(
            key: sessionKey, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info"
        )
        let accessoryID = Array(identity.deviceID.utf8)
        let accessoryInfo = accessoryX.bytes + accessoryID + identity.publicKey
        guard let accessorySignature = try? identity.signingKey.signature(for: accessoryInfo) else {
            return fail(state: 6, .unknown)
        }
        let reply = TLV8([
            (.identifier, accessoryID),
            (.publicKey, identity.publicKey),
            (.signature, Array(accessorySignature)),
        ])

        stage = .finished
        // The first controller to pair becomes the admin.
        let pairing = Pairing(identifier: controllerID, publicKey: controllerLTPK, isAdmin: true)
        let response = TLV8([
            (.state, [6]),
            (.encryptedData, sealHAP(reply.encoded, key: encryptionKey, nonce: "PS-Msg06")),
        ])
        return PairSetupStep(response: response, pairing: pairing, isFinished: true)
    }

    // MARK: - Helpers

    private func step(_ response: TLV8) -> PairSetupStep {
        PairSetupStep(response: response, pairing: nil, isFinished: false)
    }

    private mutating func fail(state: UInt8, _ code: TLVErrorCode) -> PairSetupStep {
        stage = .finished
        return PairSetupStep(response: .pairingError(state: state, code), pairing: nil, isFinished: true)
    }
}
