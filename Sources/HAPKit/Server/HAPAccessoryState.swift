import Foundation

/// Accessory-wide state shared by all connections: identity, setup code and the known pairings.
/// The Pair Setup rules that a single `PairSetupSession` cannot know about live in
/// `PairSetupRules.swift`.
public struct HAPAccessoryState: Sendable {
    public let identity: AccessoryIdentity
    public let setupCode: SetupCode
    /// Paired controllers by pairing ID.
    public var pairings: [String: Pairing]
    /// Bonjour `c#`: must be incremented whenever the accessory database changes (1...UInt32.max).
    public var configurationNumber: UInt32
    /// Served at `/accessories`. Not persisted: the app builds it on every start, see `adopt(_:)`.
    public var database = HAPAccessoryDatabase()
    /// Digest of the last adopted database; persisted, so a changed database is detected after a restart.
    public var databaseDigest: String?
    /// Connection currently running Pair Setup; only one attempt at a time is allowed.
    var pairSetupOwner: UUID?
    var failedPairSetupAttempts = 0

    public init(
        identity: AccessoryIdentity,
        setupCode: SetupCode,
        pairings: [String: Pairing] = [:],
        configurationNumber: UInt32 = 1,
        databaseDigest: String? = nil
    ) {
        self.identity = identity
        self.setupCode = setupCode
        self.pairings = pairings
        self.configurationNumber = max(configurationNumber, 1)
        self.databaseDigest = databaseDigest
    }

    public var isPaired: Bool { !pairings.isEmpty }

    /// Sets the database and increments `c#` if it differs from the last adopted one, so paired
    /// controllers re-read `/accessories` (e.g. after a service was added). Also increments when
    /// no digest was stored yet, since the controllers may know an older database.
    /// - Returns: `true` if the state changed and should be saved.
    @discardableResult
    public mutating func adopt(_ database: HAPAccessoryDatabase) -> Bool {
        self.database = database
        let digest = database.digest()
        guard digest != databaseDigest else { return false }
        databaseDigest = digest
        configurationNumber = configurationNumber == .max ? 1 : configurationNumber + 1
        return true
    }
}
