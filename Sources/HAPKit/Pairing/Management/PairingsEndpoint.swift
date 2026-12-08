/// Methods of a `/pairings` request (TLV `method`).
public enum PairingsMethod: UInt8, Sendable {
    case add = 3
    case remove = 4
    case list = 5
}

/// `POST /pairings`: lets an admin controller add, remove and list pairings (HAP 5.10–5.12).
/// Pure logic; `HAPConnection` routes verified requests here.
public enum HAPPairingsEndpoint {
    /// HAP requires room for at least 16 pairings.
    public static let maxPairings = 16

    public struct Result: Sendable, Equatable {
        public var response: TLV8
        /// True if `pairings` was modified and should be persisted.
        public var changed = false
        /// Controllers whose pairing was removed; their connections must be closed after the response.
        public var removed: [String] = []
    }

    /// Permission byte: `0x01` = admin, `0x00` = regular user.
    static func permissions(_ pairing: Pairing) -> UInt8 { pairing.isAdmin ? 1 : 0 }

    public static func handle(
        _ request: TLV8, controllerID: String, pairings: inout [String: Pairing]
    ) -> Result {
        guard request.byte(.state) == 1,
              let rawMethod = request.byte(.method), let method = PairingsMethod(rawValue: rawMethod)
        else { return Result(response: error(.unknown)) }
        // Use the stored pairing: its permissions may have changed since Pair Verify.
        guard pairings[controllerID]?.isAdmin == true else { return Result(response: error(.authentication)) }

        switch method {
        case .add: return add(request, pairings: &pairings)
        case .remove: return remove(request, pairings: &pairings)
        case .list: return Result(response: list(pairings))
        }
    }

    private static func add(_ request: TLV8, pairings: inout [String: Pairing]) -> Result {
        guard let idBytes = request[.identifier], let identifier = String(bytes: idBytes, encoding: .utf8),
              !identifier.isEmpty,
              let publicKey = request[.publicKey], publicKey.count == 32,
              let permissions = request.byte(.permissions)
        else { return Result(response: error(.unknown)) }
        let isAdmin = permissions & 0x01 != 0

        if let existing = pairings[identifier] {
            // A known controller may only change its permissions, never its key.
            guard existing.publicKey == publicKey else { return Result(response: error(.unknown)) }
            pairings[identifier]?.isAdmin = isAdmin
            return Result(response: success, changed: existing.isAdmin != isAdmin)
        }
        guard pairings.count < maxPairings else { return Result(response: error(.maxPeers)) }
        pairings[identifier] = Pairing(identifier: identifier, publicKey: publicKey, isAdmin: isAdmin)
        return Result(response: success, changed: true)
    }

    private static func remove(_ request: TLV8, pairings: inout [String: Pairing]) -> Result {
        guard let idBytes = request[.identifier], let identifier = String(bytes: idBytes, encoding: .utf8)
        else { return Result(response: error(.unknown)) }
        // Removing an unknown pairing is not an error.
        guard pairings.removeValue(forKey: identifier) != nil else { return Result(response: success) }

        var removed = [identifier]
        // Without any admin left nobody could manage the accessory, so it resets to unpaired.
        if !pairings.values.contains(where: \.isAdmin) {
            removed += pairings.keys.sorted()
            pairings.removeAll()
        }
        return Result(response: success, changed: true, removed: removed)
    }

    private static func list(_ pairings: [String: Pairing]) -> TLV8 {
        var response = TLV8([(.state, [2])])
        for (index, pairing) in pairings.values.sorted(by: { $0.identifier < $1.identifier }).enumerated() {
            if index > 0 { response.append(.separator, []) }
            response.append(.identifier, Array(pairing.identifier.utf8))
            response.append(.publicKey, pairing.publicKey)
            response.append(.permissions, permissions(pairing))
        }
        return response
    }

    private static var success: TLV8 { TLV8([(.state, [2])]) }

    private static func error(_ code: TLVErrorCode) -> TLV8 {
        TLV8([(.state, [2]), (.error, [code.rawValue])])
    }
}
