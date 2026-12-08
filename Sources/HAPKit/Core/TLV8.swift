/// Type codes used in HAP pairing messages.
public struct TLVType: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let method = TLVType(rawValue: 0x00)
    public static let identifier = TLVType(rawValue: 0x01)
    public static let salt = TLVType(rawValue: 0x02)
    public static let publicKey = TLVType(rawValue: 0x03)
    public static let proof = TLVType(rawValue: 0x04)
    public static let encryptedData = TLVType(rawValue: 0x05)
    public static let state = TLVType(rawValue: 0x06)
    public static let error = TLVType(rawValue: 0x07)
    public static let retryDelay = TLVType(rawValue: 0x08)
    public static let certificate = TLVType(rawValue: 0x09)
    public static let signature = TLVType(rawValue: 0x0A)
    public static let permissions = TLVType(rawValue: 0x0B)
    public static let fragmentData = TLVType(rawValue: 0x0C)
    public static let fragmentLast = TLVType(rawValue: 0x0D)
    public static let flags = TLVType(rawValue: 0x13)
    public static let separator = TLVType(rawValue: 0xFF)
}

/// Error codes sent in a `TLVType.error` item.
public enum TLVErrorCode: UInt8, Sendable {
    case unknown = 0x01
    case authentication = 0x02
    case backoff = 0x03
    case maxPeers = 0x04
    case maxTries = 0x05
    case unavailable = 0x06
    case busy = 0x07
}

public enum TLV8Error: Error, Equatable {
    case truncated
}

/// An ordered list of type-length-value items as used by HAP pairing.
///
/// Wire format: 1 byte type, 1 byte length, up to 255 bytes value. Longer values
/// are split into consecutive fragments of the same type; the decoder merges
/// consecutive items of the same type back together.
public struct TLV8: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var type: TLVType
        public var value: [UInt8]
    }

    public private(set) var items: [Item] = []

    public init() {}

    public init(_ items: [(TLVType, [UInt8])]) {
        for (type, value) in items { append(type, value) }
    }

    public init<C: Collection>(decoding bytes: C) throws(TLV8Error) where C.Element == UInt8 {
        let bytes = Array(bytes)
        var index = 0
        var previousType: TLVType?
        while index < bytes.count {
            guard index + 2 <= bytes.count else { throw .truncated }
            let type = TLVType(rawValue: bytes[index])
            let length = Int(bytes[index + 1])
            guard index + 2 + length <= bytes.count else { throw .truncated }
            let value = bytes[(index + 2)..<(index + 2 + length)]
            if type == previousType, !items.isEmpty {
                items[items.count - 1].value += value
            } else {
                items.append(Item(type: type, value: Array(value)))
            }
            previousType = type
            index += 2 + length
        }
    }

    public mutating func append(_ type: TLVType, _ value: [UInt8]) {
        items.append(Item(type: type, value: value))
    }

    public mutating func append(_ type: TLVType, _ value: UInt8) {
        append(type, [value])
    }

    /// The value of the first item with the given type.
    public subscript(type: TLVType) -> [UInt8]? {
        items.first { $0.type == type }?.value
    }

    /// The first item of the given type, interpreted as a single byte.
    public func byte(_ type: TLVType) -> UInt8? {
        guard let value = self[type], value.count == 1 else { return nil }
        return value[0]
    }

    public var encoded: [UInt8] {
        var result: [UInt8] = []
        for item in items {
            guard !item.value.isEmpty else {
                result += [item.type.rawValue, 0]
                continue
            }
            var offset = 0
            while offset < item.value.count {
                let chunk = item.value[offset..<min(offset + 255, item.value.count)]
                result += [item.type.rawValue, UInt8(chunk.count)]
                result += chunk
                offset += chunk.count
            }
        }
        return result
    }

    /// Error reply shared by all pairing endpoints: the expected response state plus an error code.
    public static func pairingError(state: UInt8, _ code: TLVErrorCode) -> TLV8 {
        TLV8([(.state, [state]), (.error, [code.rawValue])])
    }
}
