import Testing
@testable import HAPKit

private let admin = Pairing(identifier: "admin", publicKey: Array(repeating: 1, count: 32), isAdmin: true)
private let user = Pairing(identifier: "user", publicKey: Array(repeating: 2, count: 32), isAdmin: false)

private func pairings(_ list: Pairing...) -> [String: Pairing] {
    Dictionary(uniqueKeysWithValues: list.map { ($0.identifier, $0) })
}

private func addRequest(_ id: String, key: [UInt8], admin: Bool) -> TLV8 {
    TLV8([(.state, [1]), (.method, [3]), (.identifier, Array(id.utf8)), (.publicKey, key), (.permissions, [admin ? 1 : 0])])
}

private func removeRequest(_ id: String) -> TLV8 {
    TLV8([(.state, [1]), (.method, [4]), (.identifier, Array(id.utf8))])
}

@Test func addPairingAsAdmin() {
    var stored = pairings(admin)
    let key = Array(repeating: UInt8(3), count: 32)
    let result = HAPPairingsEndpoint.handle(addRequest("new", key: key, admin: false), controllerID: "admin", pairings: &stored)
    #expect(result.response == TLV8([(.state, [2])]))
    #expect(result.changed)
    #expect(stored["new"] == Pairing(identifier: "new", publicKey: key, isAdmin: false))
}

@Test func addExistingPairingUpdatesPermissionsOnly() {
    var stored = pairings(admin, user)
    let promote = HAPPairingsEndpoint.handle(addRequest("user", key: user.publicKey, admin: true), controllerID: "admin", pairings: &stored)
    #expect(promote.changed)
    #expect(stored["user"]?.isAdmin == true)

    let otherKey = HAPPairingsEndpoint.handle(addRequest("user", key: Array(repeating: 9, count: 32), admin: true),
                                              controllerID: "admin", pairings: &stored)
    #expect(otherKey.response.byte(.error) == TLVErrorCode.unknown.rawValue)
    #expect(stored["user"]?.publicKey == user.publicKey)
}

@Test func addPairingFailsWhenFull() {
    var stored = pairings(admin)
    for index in 1..<HAPPairingsEndpoint.maxPairings {
        stored["c\(index)"] = Pairing(identifier: "c\(index)", publicKey: Array(repeating: 4, count: 32), isAdmin: false)
    }
    let result = HAPPairingsEndpoint.handle(addRequest("x", key: Array(repeating: 5, count: 32), admin: false),
                                            controllerID: "admin", pairings: &stored)
    #expect(result.response.byte(.error) == TLVErrorCode.maxPeers.rawValue)
    #expect(!result.changed)
}

@Test func nonAdminIsRejected() {
    var stored = pairings(admin, user)
    for request in [addRequest("x", key: Array(repeating: 5, count: 32), admin: true), removeRequest("admin"),
                    TLV8([(.state, [1]), (.method, [5])])] {
        let result = HAPPairingsEndpoint.handle(request, controllerID: "user", pairings: &stored)
        #expect(result.response.byte(.error) == TLVErrorCode.authentication.rawValue)
    }
    #expect(stored == pairings(admin, user))
}

@Test func removePairing() {
    var stored = pairings(admin, user)
    let result = HAPPairingsEndpoint.handle(removeRequest("user"), controllerID: "admin", pairings: &stored)
    #expect(result.response == TLV8([(.state, [2])]))
    #expect(result.removed == ["user"])
    #expect(stored == pairings(admin))

    let unknown = HAPPairingsEndpoint.handle(removeRequest("ghost"), controllerID: "admin", pairings: &stored)
    #expect(unknown.response == TLV8([(.state, [2])]))
    #expect(!unknown.changed)
}

@Test func removingLastAdminClearsAllPairings() {
    var stored = pairings(admin, user)
    let result = HAPPairingsEndpoint.handle(removeRequest("admin"), controllerID: "admin", pairings: &stored)
    #expect(result.changed)
    #expect(result.removed == ["admin", "user"])
    #expect(stored.isEmpty)
}

@Test func listPairingsWithSeparators() throws {
    var stored = pairings(admin, user)
    let result = HAPPairingsEndpoint.handle(TLV8([(.state, [1]), (.method, [5])]), controllerID: "admin", pairings: &stored)
    let expected = TLV8([
        (.state, [2]),
        (.identifier, Array("admin".utf8)), (.publicKey, admin.publicKey), (.permissions, [1]),
        (.separator, []),
        (.identifier, Array("user".utf8)), (.publicKey, user.publicKey), (.permissions, [0]),
    ])
    #expect(result.response == expected)
    #expect(try TLV8(decoding: result.response.encoded) == expected)
    #expect(!result.changed)
}
