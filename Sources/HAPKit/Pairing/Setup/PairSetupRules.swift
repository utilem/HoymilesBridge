import Foundation

/// Accessory-wide Pair Setup rules that a single `PairSetupSession` cannot know about:
/// no Pair Setup once paired, only one attempt at a time, at most 100 failed attempts.
extension HAPAccessoryState {
    public static let maxPairSetupAttempts = 100

    /// Takes the Pair Setup lock for `connection` on M1, or returns the M2 error if it may not start.
    mutating func beginPairSetup(on connection: UUID) -> TLV8? {
        if isPaired { return .pairingError(state: 2, .unavailable) }
        if failedPairSetupAttempts >= Self.maxPairSetupAttempts { return .pairingError(state: 2, .maxTries) }
        if let owner = pairSetupOwner, owner != connection { return .pairingError(state: 2, .busy) }
        pairSetupOwner = connection
        return nil
    }

    /// Releases the lock after the session finished; stores a new pairing or counts a wrong setup code.
    mutating func finishPairSetup(_ step: PairSetupStep) {
        pairSetupOwner = nil
        if let pairing = step.pairing {
            pairings[pairing.identifier] = pairing
        } else if step.response.byte(.error) == TLVErrorCode.authentication.rawValue {
            failedPairSetupAttempts += 1
        }
    }

    /// Must be called when a connection goes away so a stalled Pair Setup does not block others.
    public mutating func connectionClosed(_ id: UUID) {
        if pairSetupOwner == id { pairSetupOwner = nil }
    }
}
