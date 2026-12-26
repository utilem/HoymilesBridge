import CryptoKit
import Foundation

public enum HAPStorageError: Error, Equatable {
    case unsupportedVersion(Int)
    case invalidSigningKey
    case invalidSetupCode
    case invalidPairing(String)
}

/// Persists everything that must survive a restart as one JSON file: identity, setup code,
/// pairings and the configuration number. Losing this file means iOS no longer knows the bridge.
///
/// The file contains the accessory's private key, so it is written with permissions 0600.
public struct HAPStorage: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Stores the state in `~/Library/Application Support/<applicationName>/accessory.json`.
    public init(applicationName: String) {
        self.init(fileURL: Self.defaultURL(applicationName: applicationName))
    }

    /// `~/Library/Application Support/<applicationName>/accessory.json`
    public static func defaultURL(applicationName: String) -> URL {
        URL.applicationSupportDirectory
            .appending(path: applicationName, directoryHint: .isDirectory)
            .appending(path: "accessory.json")
    }

    /// Returns `nil` if no file exists yet; throws if the file exists but is unreadable or invalid.
    public func load() throws -> HAPAccessoryState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        let stored = try JSONDecoder().decode(StoredAccessory.self, from: data)
        return try stored.state()
    }

    public func save(_ state: HAPAccessoryState) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(StoredAccessory(state))
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Loads the saved state or, on first launch, creates a new identity and setup code and saves it.
    public func loadOrCreate() throws -> HAPAccessoryState {
        if let state = try load() { return state }
        let state = HAPAccessoryState(identity: .generate(), setupCode: .random())
        try save(state)
        return state
    }
}

// MARK: - File format

/// On-disk representation. Keys and public keys are `Data`, which `JSONEncoder` writes as Base64.
private struct StoredAccessory: Codable {
    static let currentVersion = 1

    struct StoredPairing: Codable {
        var identifier: String
        var publicKey: Data
        var isAdmin: Bool
    }

    var version: Int
    var deviceID: String
    var signingKey: Data
    var setupCode: String
    var configurationNumber: UInt32
    /// Optional, so files written before it existed still load.
    var databaseDigest: String?
    var pairings: [StoredPairing]

    init(_ state: HAPAccessoryState) {
        version = Self.currentVersion
        deviceID = state.identity.deviceID
        signingKey = state.identity.signingKey.rawRepresentation
        setupCode = state.setupCode.description
        configurationNumber = state.configurationNumber
        databaseDigest = state.databaseDigest
        pairings = state.pairings.values
            .sorted { $0.identifier < $1.identifier }
            .map { StoredPairing(identifier: $0.identifier, publicKey: Data($0.publicKey), isAdmin: $0.isAdmin) }
    }

    func state() throws -> HAPAccessoryState {
        guard version == Self.currentVersion else { throw HAPStorageError.unsupportedVersion(version) }
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: signingKey) else {
            throw HAPStorageError.invalidSigningKey
        }
        guard let code = SetupCode(setupCode) else { throw HAPStorageError.invalidSetupCode }

        var byID: [String: Pairing] = [:]
        for stored in pairings {
            guard !stored.identifier.isEmpty, stored.publicKey.count == 32 else {
                throw HAPStorageError.invalidPairing(stored.identifier)
            }
            byID[stored.identifier] = Pairing(
                identifier: stored.identifier, publicKey: Array(stored.publicKey), isAdmin: stored.isAdmin
            )
        }
        return HAPAccessoryState(
            identity: AccessoryIdentity(deviceID: deviceID, signingKey: key),
            setupCode: code,
            pairings: byID,
            configurationNumber: configurationNumber,
            databaseDigest: databaseDigest
        )
    }
}
