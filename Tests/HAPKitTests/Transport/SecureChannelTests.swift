import CryptoKit
import Testing
@testable import HAPKit

struct SecureChannelTests {
    let readKey = SymmetricKey(size: .bits256)
    let writeKey = SymmetricKey(size: .bits256)

    /// Returns an accessory channel and the matching controller (iOS) channel.
    func makePair() -> (accessory: SecureChannel, controller: SecureChannel) {
        (SecureChannel(sendKey: readKey, receiveKey: writeKey),
         SecureChannel(sendKey: writeKey, receiveKey: readKey))
    }

    @Test func roundTripBothDirections() throws {
        var (accessory, controller) = makePair()
        let request = Array("GET /accessories HTTP/1.1\r\n\r\n".utf8)
        #expect(try accessory.decrypt(controller.encrypt(request)) == request)

        let response = Array("HTTP/1.1 200 OK\r\n\r\n".utf8)
        #expect(try controller.decrypt(accessory.encrypt(response)) == response)
    }

    @Test func frameLayout() {
        var (accessory, _) = makePair()
        let frame = accessory.encrypt(Array(repeating: 0x41, count: 300))
        // 300 = 0x012C, little-endian length prefix
        #expect(frame.prefix(2) == [0x2C, 0x01])
        #expect(frame.count == 2 + 300 + 16)
    }

    @Test func largePayloadIsSplitIntoFrames() throws {
        var (accessory, controller) = makePair()
        let payload = randomBytes(2500)
        let wire = accessory.encrypt(payload)
        // 1024 + 1024 + 452 bytes, each with 2-byte length and 16-byte tag
        #expect(wire.count == 2500 + 3 * 18)
        #expect(try controller.decrypt(wire) == payload)
    }

    @Test func counterChangesCiphertext() throws {
        var (accessory, controller) = makePair()
        let message = Array("same".utf8)
        let first = accessory.encrypt(message)
        let second = accessory.encrypt(message)
        #expect(first != second)
        #expect(try controller.decrypt(first + second) == message + message)
    }

    @Test func partialFramesAreBuffered() throws {
        var (accessory, controller) = makePair()
        let message = Array("Hello HomeKit".utf8)
        let wire = controller.encrypt(message)
        var received: [UInt8] = []
        for byte in wire {
            received += try accessory.decrypt([byte])
        }
        #expect(received == message)
    }

    @Test func tamperedFrameIsRejected() {
        var (accessory, controller) = makePair()
        var wire = controller.encrypt(Array("secret".utf8))
        wire[4] ^= 0x01
        #expect(throws: SecureChannelError.authenticationFailed) { try accessory.decrypt(wire) }
    }

    @Test func replayedFrameIsRejected() throws {
        var (accessory, controller) = makePair()
        let wire = controller.encrypt(Array("once".utf8))
        _ = try accessory.decrypt(wire)
        #expect(throws: SecureChannelError.authenticationFailed) { try accessory.decrypt(wire) }
    }

    @Test func oversizedLengthIsRejected() {
        var (accessory, _) = makePair()
        #expect(throws: SecureChannelError.frameTooLarge(1025)) { try accessory.decrypt([0x01, 0x04]) }
    }
}
