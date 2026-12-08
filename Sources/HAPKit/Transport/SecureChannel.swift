import CryptoKit

/// Errors that end an encrypted HAP session. The caller must close the connection.
public enum SecureChannelError: Error, Equatable {
    /// A frame announced a length above the 1024-byte maximum.
    case frameTooLarge(Int)
    /// The Poly1305 tag did not match (wrong key, wrong counter, or tampered data).
    case authenticationFailed
}

/// Encrypted HAP transport used after Pair Verify, for all further HTTP traffic on the connection.
///
/// Each frame on the wire is:
///
///     length (2 bytes, little-endian, max. 1024)  – also used as AAD
///     ciphertext (length bytes)
///     Poly1305 tag (16 bytes)
///
/// The ChaCha20-Poly1305 nonce is 4 zero bytes followed by a 64-bit little-endian counter.
/// Each direction has its own key and counter, both starting at 0 and incremented per frame.
/// The type is pure (no networking), so the server feeds it raw TCP bytes.
public struct SecureChannel: Sendable {
    public static let maxFrameLength = 1024
    static let tagLength = 16

    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var buffer: [UInt8] = []

    /// Accessory side: encrypts with the read key, decrypts with the write key.
    public init(accessory keys: SessionKeys) {
        self.init(sendKey: keys.accessoryToController, receiveKey: keys.controllerToAccessory)
    }

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    /// Encrypts outgoing data, split into as many frames as needed.
    public mutating func encrypt(_ plaintext: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        var offset = 0
        repeat {
            let chunk = Array(plaintext[offset..<min(offset + Self.maxFrameLength, plaintext.count)])
            let aad = Self.lengthBytes(chunk.count)
            // Force try: sealing only fails for invalid key sizes, and HAP keys are always 32 bytes.
            let box = try! ChaChaPoly.seal(chunk, using: sendKey, nonce: Self.nonce(sendCounter), authenticating: aad)
            sendCounter += 1
            output += aad + Array(box.ciphertext) + Array(box.tag)
            offset += chunk.count
        } while offset < plaintext.count
        return output
    }

    /// Feeds received TCP bytes and returns the plaintext of all frames completed so far.
    /// Incomplete frames stay buffered until more bytes arrive.
    public mutating func decrypt(_ bytes: [UInt8]) throws(SecureChannelError) -> [UInt8] {
        buffer += bytes
        var output: [UInt8] = []
        while buffer.count >= 2 {
            let length = Int(buffer[0]) | Int(buffer[1]) << 8
            guard length <= Self.maxFrameLength else { throw .frameTooLarge(length) }
            let frameLength = 2 + length + Self.tagLength
            guard buffer.count >= frameLength else { break }

            let aad = Array(buffer[0..<2])
            let ciphertext = buffer[2..<(2 + length)]
            let tag = buffer[(2 + length)..<frameLength]
            guard let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter), ciphertext: ciphertext, tag: tag),
                  let plaintext = try? ChaChaPoly.open(box, using: receiveKey, authenticating: aad)
            else { throw .authenticationFailed }

            receiveCounter += 1
            output += plaintext
            buffer.removeFirst(frameLength)
        }
        return output
    }

    // MARK: - Helpers

    private static func lengthBytes(_ length: Int) -> [UInt8] {
        [UInt8(length & 0xFF), UInt8(length >> 8)]
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        let counterBytes = withUnsafeBytes(of: counter.littleEndian) { Array($0) }
        // Force try: 12 bytes are always a valid ChaCha20-Poly1305 nonce.
        return try! ChaChaPoly.Nonce(data: [0, 0, 0, 0] + counterBytes)
    }
}
