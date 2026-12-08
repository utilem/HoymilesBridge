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
    /// Served at `/accessories`. Not persisted: the app builds it on every start.
    public var database = HAPAccessoryDatabase()
    /// Connection currently running Pair Setup; only one attempt at a time is allowed.
    var pairSetupOwner: UUID?
    var failedPairSetupAttempts = 0

    public init(
        identity: AccessoryIdentity,
        setupCode: SetupCode,
        pairings: [String: Pairing] = [:],
        configurationNumber: UInt32 = 1
    ) {
        self.identity = identity
        self.setupCode = setupCode
        self.pairings = pairings
        self.configurationNumber = max(configurationNumber, 1)
    }

    public var isPaired: Bool { !pairings.isEmpty }
}
