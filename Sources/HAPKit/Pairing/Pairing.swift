import CryptoKit
import Foundation

/// Long-term identity of the accessory. Must be persisted: if it changes,
/// iOS treats the bridge as a new, unknown accessory.
public struct AccessoryIdentity: Sendable {
    /// Accessory pairing ID in the form "XX:XX:XX:XX:XX:XX" (also advertised via Bonjour as `id`).
    public let deviceID: String
    /// Ed25519 long-term key pair (AccessoryLTSK / AccessoryLTPK).
    public let signingKey: Curve25519.Signing.PrivateKey

    public init(deviceID: String, signingKey: Curve25519.Signing.PrivateKey) {
        self.deviceID = deviceID
        self.signingKey = signingKey
    }

    public static func generate() -> AccessoryIdentity {
        let deviceID = randomBytes(6).map { String(format: "%02X", $0) }.joined(separator: ":")
        return AccessoryIdentity(deviceID: deviceID, signingKey: Curve25519.Signing.PrivateKey())
    }

    public var publicKey: [UInt8] { Array(signingKey.publicKey.rawRepresentation) }
}

/// A paired iOS controller, identified by its pairing ID and Ed25519 public key.
public struct Pairing: Sendable, Codable, Equatable {
    public let identifier: String
    public let publicKey: [UInt8]
    public var isAdmin: Bool

    public init(identifier: String, publicKey: [UInt8], isAdmin: Bool) {
        self.identifier = identifier
        self.publicKey = publicKey
        self.isAdmin = isAdmin
    }
}

/// The 8-digit HomeKit setup code in the form "XXX-XX-XXX".
public struct SetupCode: Sendable, Equatable, CustomStringConvertible {
    public let description: String

    /// Codes the HAP specification forbids because they are too easy to guess.
    private static let forbidden: Set<String> = [
        "000-00-000", "111-11-111", "222-22-222", "333-33-333", "444-44-444",
        "555-55-555", "666-66-666", "777-77-777", "888-88-888", "999-99-999",
        "123-45-678", "876-54-321",
    ]

    /// Accepts "12345678" or "123-45-678".
    public init?(_ string: String) {
        let digits = string.filter { $0 != "-" }
        guard digits.count == 8, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        let chars = Array(digits)
        let formatted = "\(String(chars[0..<3]))-\(String(chars[3..<5]))-\(String(chars[5..<8]))"
        guard !Self.forbidden.contains(formatted) else { return nil }
        description = formatted
    }

    public static func random() -> SetupCode {
        while true {
            let digits = (0..<8).map { _ in String(Int.random(in: 0...9)) }.joined()
            if let code = SetupCode(digits) { return code }
        }
    }
}
