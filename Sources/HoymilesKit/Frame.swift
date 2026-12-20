import Foundation

/// Command IDs (app → DTU). Responses come back with 0xA2 instead of 0xA3
/// in the high byte. Only what we use is listed; see hoymiles_wifi/const.py
/// for the full set.
public enum Command: UInt16, Sendable {
    case appInformationData = 0xA301
    case getConfig = 0xA309
    case setConfig = 0xA310
    case realDataNew = 0xA311
    case appGetHistPower = 0xA315
}

public enum FrameError: Error, Equatable, Sendable {
    case tooShort(Int)
    case badMagic
    case lengthMismatch(expected: Int, actual: Int)
    case crcMismatch(expected: UInt16, actual: UInt16)
}

/// Wire format (all integers big-endian):
///
///     0  1   2  3     4  5      6  7    8  9      10 ...
///    "H""M"  command  sequence  crc16  length    protobuf payload
///
/// `length` is the total frame size including the 10-byte header;
/// `crc16` is CRC-16/MODBUS over the payload only.
enum Frame {
    static let headerSize = 10
    static let magic: [UInt8] = [0x48, 0x4D] // "HM"

    static func encode(command: UInt16, sequence: UInt16, payload: Data) -> Data {
        var frame = Data(magic)
        frame.appendBigEndian(command)
        frame.appendBigEndian(sequence)
        frame.appendBigEndian(CRC16.modbus(payload))
        frame.appendBigEndian(UInt16(payload.count + headerSize))
        frame.append(payload)
        return frame
    }

    /// Total frame length announced in the header, once at least 10 bytes are present.
    static func announcedLength(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= headerSize else { return nil }
        return Int(bytes[8]) << 8 | Int(bytes[9])
    }

    struct Decoded {
        let command: UInt16
        let sequence: UInt16
        let payload: [UInt8]
    }

    static func decode(_ bytes: [UInt8]) throws -> Decoded {
        guard bytes.count >= headerSize else { throw FrameError.tooShort(bytes.count) }
        guard bytes[0] == magic[0], bytes[1] == magic[1] else { throw FrameError.badMagic }

        let command = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let sequence = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        let crc = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let length = Int(bytes[8]) << 8 | Int(bytes[9])

        guard length == bytes.count else {
            throw FrameError.lengthMismatch(expected: length, actual: bytes.count)
        }
        let payload = Array(bytes[headerSize..<length])
        let actual = CRC16.modbus(payload)
        guard actual == crc else { throw FrameError.crcMismatch(expected: crc, actual: actual) }

        return Decoded(command: command, sequence: sequence, payload: payload)
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }
}
