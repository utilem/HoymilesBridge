import Foundation

// A deliberately tiny protobuf (proto3) encoder/decoder.
// We only need varints and length-delimited fields, so this avoids
// pulling in swift-protobuf and a protoc code-generation step.

enum ProtobufError: Error, Equatable {
    case truncated
    case malformedVarint
    case unsupportedWireType(UInt8)
}

struct ProtoWriter {
    private(set) var data = Data()

    private mutating func varint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: v) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    private mutating func key(_ field: Int, wireType: UInt8) {
        varint(UInt64(field) << 3 | UInt64(wireType))
    }

    /// proto3 semantics: default values (0) are not written.
    mutating func int32(_ field: Int, _ value: Int32) {
        guard value != 0 else { return }
        key(field, wireType: 0)
        // Negative int32 values are sign-extended to 64 bits on the wire.
        varint(UInt64(bitPattern: Int64(value)))
    }

    mutating func uint32(_ field: Int, _ value: UInt32) {
        guard value != 0 else { return }
        key(field, wireType: 0)
        varint(UInt64(value))
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        guard !value.isEmpty else { return }
        key(field, wireType: 2)
        varint(UInt64(value.count))
        data.append(value)
    }
}

struct ProtoReader {
    enum Value {
        case varint(UInt64)
        case fixed64(UInt64)
        case lengthDelimited([UInt8])
        case fixed32(UInt32)

        var int32: Int32 {
            if case .varint(let v) = self { return Int32(truncatingIfNeeded: v) }
            return 0
        }
        var int64: Int64 {
            if case .varint(let v) = self { return Int64(bitPattern: v) }
            return 0
        }
        var uint64: UInt64 {
            if case .varint(let v) = self { return v }
            return 0
        }
        var bytes: [UInt8] {
            if case .lengthDelimited(let b) = self { return b }
            return []
        }
        var string: String { String(decoding: bytes, as: UTF8.self) }

        /// Elements of a `repeated int32` field. proto3 packs them into one
        /// length-delimited value, but parsers must accept unpacked ones too.
        func int32s() throws -> [Int32] {
            switch self {
            case .varint(let v):
                return [Int32(truncatingIfNeeded: v)]
            case .lengthDelimited(let b):
                var r = ProtoReader(b)
                var result: [Int32] = []
                while r.index < r.bytes.count {
                    result.append(Int32(truncatingIfNeeded: try r.readVarint()))
                }
                return result
            default:
                return []
            }
        }
    }

    private let bytes: [UInt8]
    private var index = 0

    init<C: Collection>(_ bytes: C) where C.Element == UInt8 {
        self.bytes = Array(bytes)
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard index < bytes.count else { throw ProtobufError.truncated }
            guard shift < 64 else { throw ProtobufError.malformedVarint }
            let byte = bytes[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    private mutating func readFixed(_ count: Int) throws -> UInt64 {
        guard index + count <= bytes.count else { throw ProtobufError.truncated }
        var value: UInt64 = 0
        for i in 0..<count { value |= UInt64(bytes[index + i]) << (8 * UInt64(i)) }
        index += count
        return value
    }

    /// Returns the next field, or nil at the end of the message.
    mutating func next() throws -> (field: Int, value: Value)? {
        guard index < bytes.count else { return nil }
        let key = try readVarint()
        let field = Int(key >> 3)
        let wireType = UInt8(key & 0x7)
        switch wireType {
        case 0:
            return (field, .varint(try readVarint()))
        case 1:
            return (field, .fixed64(try readFixed(8)))
        case 2:
            let length = Int(try readVarint())
            guard length >= 0, index + length <= bytes.count else { throw ProtobufError.truncated }
            defer { index += length }
            return (field, .lengthDelimited(Array(bytes[index..<index + length])))
        case 5:
            return (field, .fixed32(UInt32(try readFixed(4))))
        default:
            throw ProtobufError.unsupportedWireType(wireType)
        }
    }
}
