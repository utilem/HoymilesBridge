/// SRP-6a group parameters.
public struct SRPGroup: Sendable {
    let prime: BigUInt
    let generator: BigUInt

    /// Length of N in bytes; A, B and S are always padded to this length.
    var byteCount: Int { (prime.bitWidth + 7) / 8 }

    /// The 3072-bit group from RFC 5054 with g = 5, as required by HomeKit.
    public static let rfc5054_3072 = SRPGroup(
        prime: BigUInt(bytes: hexBytes("""
            FFFFFFFF FFFFFFFF C90FDAA2 2168C234 C4C6628B 80DC1CD1 29024E08 8A67CC74
            020BBEA6 3B139B22 514A0879 8E3404DD EF9519B3 CD3A431B 302B0A6D F25F1437
            4FE1356D 6D51C245 E485B576 625E7EC6 F44C42E9 A637ED6B 0BFF5CB6 F406B7ED
            EE386BFB 5A899FA5 AE9F2411 7C4B1FE6 49286651 ECE45B3D C2007CB8 A163BF05
            98DA4836 1C55D39A 69163FA8 FD24CF5F 83655D23 DCA3AD96 1C62F356 208552BB
            9ED52907 7096966D 670C354E 4ABC9804 F1746C08 CA18217C 32905E46 2E36CE3B
            E39E772C 180E8603 9B2783A2 EC07A28F B5C55DF0 6F4C52C9 DE2BCBF6 95581718
            3995497C EA956AE5 15D22618 98FA0510 15728E5A 8AAAC42D AD33170D 04507A33
            A85521AB DF1CBA64 ECFB8504 58DBEF0A 8AEA7157 5D060C7D B3970F85 A6E1E4C7
            ABF5AE8C DB0933D7 1E8C94E0 4A25619D CEE3D226 1AD2EE6B F12FFA06 D98A0864
            D8760273 3EC86A64 521F2B18 177B200C BBE11757 7A615D6C 770988C0 BAD946E2
            08E24FA0 74E5AB31 43DB5BFC E0FD108E 4B82D120 A93AD2CA FFFFFFFF FFFFFFFF
            """)),
        generator: BigUInt(5)
    )
}

public enum SRPError: Error, Equatable {
    /// The client's public key A is zero modulo N (would make S predictable).
    case invalidClientPublicKey
    /// The client's proof M1 does not match, i.e. the setup code was wrong.
    case authenticationFailed
}

/// Server ("accessory") side of SRP-6a as used by HomeKit Pair Setup.
///
/// HAP specifics: SHA-512, username `"Pair-Setup"`, password = setup code `"XXX-XX-XXX"`,
/// 16-byte salt, and A/B/S padded to 384 bytes inside the hashes.
///
///     x  = H(s | H(I | ":" | P))      v  = g^x
///     k  = H(N | PAD(g))              B  = k*v + g^b
///     u  = H(PAD(A) | PAD(B))         S  = (A * v^u)^b
///     K  = H(PAD(S))
///     M1 = H(H(N) xor H(g) | H(I) | s | PAD(A) | PAD(B) | K)
///     M2 = H(PAD(A) | M1 | K)
public struct SRPServer: Sendable {
    public let username: String
    public let salt: [UInt8]
    /// B, padded to the group size (384 bytes for HAP).
    public let publicKey: [UInt8]

    private let group: SRPGroup
    let verifier: BigUInt
    private let secret: BigUInt
    private let publicKeyValue: BigUInt

    /// - Parameters:
    ///   - salt: Random 16 bytes if `nil`.
    ///   - secret: The private value b; random 32 bytes if `nil`. Only pass a fixed value in tests.
    public init(
        username: String = "Pair-Setup",
        password: String,
        group: SRPGroup = .rfc5054_3072,
        salt: [UInt8]? = nil,
        secret: [UInt8]? = nil
    ) {
        self.username = username
        self.group = group
        self.salt = salt ?? randomBytes(16)

        let x = BigUInt(bytes: sha512(self.salt, sha512(Array("\(username):\(password)".utf8))))
        verifier = group.generator.power(x, modulo: group.prime)
        self.secret = BigUInt(bytes: secret ?? randomBytes(32))

        let k = BigUInt(bytes: sha512(
            group.prime.bytes(count: group.byteCount),
            group.generator.bytes(count: group.byteCount)
        ))
        publicKeyValue = k.multiplied(by: verifier, modulo: group.prime)
            .adding(group.generator.power(self.secret, modulo: group.prime), modulo: group.prime)
        publicKey = publicKeyValue.bytes(count: group.byteCount)
    }

    /// Checks the client's proof and derives the shared session key.
    ///
    /// - Parameters:
    ///   - clientPublicKey: A, as sent by the iOS device in Pair Setup M3.
    ///   - clientProof: M1, as sent in Pair Setup M3.
    /// - Returns: The session key K and the server proof M2 to send back in M4.
    public func verify(
        clientPublicKey: [UInt8],
        clientProof: [UInt8]
    ) throws(SRPError) -> (sessionKey: [UInt8], serverProof: [UInt8]) {
        let n = group.prime
        let a = BigUInt(bytes: clientPublicKey)
        guard clientPublicKey.count <= group.byteCount, !(a % n).isZero else {
            throw .invalidClientPublicKey
        }
        let paddedA = a.bytes(count: group.byteCount)

        let u = BigUInt(bytes: sha512(paddedA, publicKey))
        let base = a.multiplied(by: verifier.power(u, modulo: n), modulo: n)
        let s = base.power(secret, modulo: n)
        let sessionKey = sha512(s.bytes(count: group.byteCount))

        let hashN = sha512(n.bytes(count: group.byteCount))
        let hashG = sha512(group.generator.bytes)
        let expectedProof = sha512(
            zip(hashN, hashG).map { $0 ^ $1 },
            sha512(Array(username.utf8)),
            salt,
            paddedA,
            publicKey,
            sessionKey
        )
        guard constantTimeEquals(expectedProof, clientProof) else {
            throw .authenticationFailed
        }
        return (sessionKey, sha512(paddedA, clientProof, sessionKey))
    }
}

// MARK: - Helpers

private func hexBytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex.filter(\.isHexDigit))
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}
