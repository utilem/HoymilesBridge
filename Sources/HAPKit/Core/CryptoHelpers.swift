import CryptoKit
import Foundation

func sha512(_ parts: [UInt8]...) -> [UInt8] {
    var hasher = SHA512()
    for part in parts { hasher.update(data: part) }
    return Array(hasher.finalize())
}

func randomBytes(_ count: Int) -> [UInt8] {
    // SystemRandomNumberGenerator is cryptographically secure on Apple platforms.
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
}

func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
}

/// HKDF-SHA512 with a 32-byte output, as used for all HAP key derivations.
func hkdfSHA512(key: [UInt8], salt: String, info: String) -> SymmetricKey {
    HKDF<SHA512>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: key),
        salt: Array(salt.utf8),
        info: Array(info.utf8),
        outputByteCount: 32
    )
}

extension SymmetricKey {
    var bytes: [UInt8] { withUnsafeBytes { Array($0) } }
}

extension ChaChaPoly.Nonce {
    /// HAP pairing nonces are 8-byte ASCII labels like "PS-Msg05", left-padded with 4 zero bytes.
    static func hap(_ label: String) -> ChaChaPoly.Nonce {
        precondition(label.utf8.count == 8, "HAP nonce labels are 8 bytes")
        // Force try: 12 bytes are always a valid ChaCha20-Poly1305 nonce.
        return try! ChaChaPoly.Nonce(data: [0, 0, 0, 0] + Array(label.utf8))
    }
}

/// Encrypts for an `encryptedData` TLV item: ciphertext followed by the 16-byte tag.
func sealHAP(_ plaintext: [UInt8], key: SymmetricKey, nonce: String) -> [UInt8] {
    // Force try: sealing only fails for invalid key sizes, and HAP keys are always 32 bytes.
    let box = try! ChaChaPoly.seal(plaintext, using: key, nonce: .hap(nonce))
    return Array(box.ciphertext) + Array(box.tag)
}

/// Decrypts an `encryptedData` TLV item. Returns `nil` if the data is too short or the tag does not match.
func openHAP(_ data: [UInt8], key: SymmetricKey, nonce: String) -> [UInt8]? {
    guard data.count >= 16,
          let box = try? ChaChaPoly.SealedBox(nonce: .hap(nonce), ciphertext: data.dropLast(16), tag: data.suffix(16)),
          let plaintext = try? ChaChaPoly.open(box, using: key)
    else { return nil }
    return Array(plaintext)
}
