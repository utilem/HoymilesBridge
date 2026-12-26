import CryptoKit
import Foundation

/// Value of a characteristic as it appears in HAP JSON.
public enum HAPValue: Sendable, Equatable, Codable {
    case bool(Bool)
    case int(Int)
    case float(Double)
    case string(String)

    /// JSONDecoder is strict about types, so trying Bool, Int, Double, String in this order is unambiguous.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .float(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .float(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

public enum HAPFormat: String, Sendable, Encodable {
    case bool, uint8, uint16, uint32, uint64, int, float, string, tlv8, data
}

public enum HAPPermission: String, Sendable, Encodable {
    /// Paired read, paired write, notify (events).
    case read = "pr", write = "pw", events = "ev"
}

public enum HAPUnit: String, Sendable, Encodable {
    case celsius, percentage, arcdegrees, lux, seconds
}

/// Address of a characteristic: accessory ID + instance ID, as used by `/characteristics?id=1.11`.
public struct HAPCharacteristicID: Sendable, Hashable {
    public var aid: Int
    public var iid: Int

    public init(aid: Int, iid: Int) {
        self.aid = aid
        self.iid = iid
    }
}

public struct HAPCharacteristic: Sendable, Equatable, Encodable {
    public var iid: Int
    /// Apple-defined types use the short UUID form, e.g. `"6B"`.
    public var type: String
    public var format: HAPFormat
    public var perms: [HAPPermission]
    /// `nil` for write-only characteristics such as Identify (HAP forbids a value there).
    public var value: HAPValue?
    public var unit: HAPUnit?
    public var minValue: Double?
    public var maxValue: Double?

    public init(
        iid: Int, type: String, format: HAPFormat, perms: [HAPPermission], value: HAPValue? = nil,
        unit: HAPUnit? = nil, minValue: Double? = nil, maxValue: Double? = nil
    ) {
        self.iid = iid
        self.type = type
        self.format = format
        self.perms = perms
        self.value = value
        self.unit = unit
        self.minValue = minValue
        self.maxValue = maxValue
    }

    static func string(iid: Int, type: String, _ value: String) -> HAPCharacteristic {
        HAPCharacteristic(iid: iid, type: type, format: .string, perms: [.read], value: .string(value))
    }
}

public struct HAPService: Sendable, Equatable, Encodable {
    public var iid: Int
    public var type: String
    public var primary: Bool?
    public var characteristics: [HAPCharacteristic]

    public init(iid: Int, type: String, primary: Bool? = nil, characteristics: [HAPCharacteristic]) {
        self.iid = iid
        self.type = type
        self.primary = primary
        self.characteristics = characteristics
    }
}

public struct HAPAccessory: Sendable, Equatable, Encodable {
    public var aid: Int
    public var services: [HAPService]

    public init(aid: Int, services: [HAPService]) {
        self.aid = aid
        self.services = services
    }
}

/// The attribute database served at `/accessories`. Instance IDs must be unique per accessory and
/// stay stable across restarts – otherwise `c#` has to be incremented.
public struct HAPAccessoryDatabase: Sendable, Equatable, Encodable {
    public var accessories: [HAPAccessory]

    public init(accessories: [HAPAccessory] = []) {
        self.accessories = accessories
    }

    /// JSON body for `GET /accessories`.
    public func json() -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Encoding plain structs and enums cannot fail.
        return (try? Array(encoder.encode(self))) ?? []
    }

    /// SHA-256 of the sorted JSON, stable across launches as long as structure and values are equal.
    public func digest() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func characteristic(_ id: HAPCharacteristicID) -> HAPCharacteristic? {
        for accessory in accessories where accessory.aid == id.aid {
            for service in accessory.services {
                if let characteristic = service.characteristics.first(where: { $0.iid == id.iid }) {
                    return characteristic
                }
            }
        }
        return nil
    }

    /// Returns `false` if the characteristic does not exist.
    @discardableResult
    public mutating func setValue(_ value: HAPValue, for id: HAPCharacteristicID) -> Bool {
        guard let a = accessories.firstIndex(where: { $0.aid == id.aid }) else { return false }
        for s in accessories[a].services.indices {
            if let c = accessories[a].services[s].characteristics.firstIndex(where: { $0.iid == id.iid }) {
                accessories[a].services[s].characteristics[c].value = value
                return true
            }
        }
        return false
    }
}

// MARK: - Light sensor

extension HAPAccessoryDatabase {
    /// Current Ambient Light Level of the light sensor.
    public static let lightLevelID = HAPCharacteristicID(aid: 1, iid: 11)
    /// HAP requires lux in 0.0001...100000; 0 is not a valid value.
    public static let minimumLux = 0.0001
    public static let maximumLux = 100_000.0
    /// Contact Sensor State of the optional status sensor: 0 = contact (all fine), 1 = no contact (fault).
    public static let faultContactID = HAPCharacteristicID(aid: 1, iid: 14)

    /// A single accessory with one light sensor service.
    /// - Parameter faultSensorName: Adds a contact sensor that opens on a fault. The Home app can
    ///   notify about it on every device, unlike a characteristic such as Status Fault.
    public static func lightSensor(
        name: String, manufacturer: String, model: String, serialNumber: String, firmwareRevision: String,
        faultSensorName: String? = nil
    ) -> HAPAccessoryDatabase {
        let information = HAPService(iid: 1, type: "3E", characteristics: [
            HAPCharacteristic(iid: 2, type: "14", format: .bool, perms: [.write]),
            .string(iid: 3, type: "20", manufacturer),
            .string(iid: 4, type: "21", model),
            .string(iid: 5, type: "23", name),
            .string(iid: 6, type: "30", serialNumber),
            .string(iid: 7, type: "52", firmwareRevision),
        ])
        let protocolInformation = HAPService(iid: 8, type: "A2", characteristics: [
            .string(iid: 9, type: "37", "1.1.0"),
        ])
        let sensor = HAPService(iid: 10, type: "84", primary: true, characteristics: [
            HAPCharacteristic(
                iid: lightLevelID.iid, type: "6B", format: .float, perms: [.read, .events],
                value: .float(minimumLux), unit: .lux, minValue: minimumLux, maxValue: maximumLux
            ),
            .string(iid: 12, type: "23", name),
        ])
        var services = [information, protocolInformation, sensor]
        if let faultSensorName {
            services.append(HAPService(iid: 13, type: "80", characteristics: [
                HAPCharacteristic(
                    iid: faultContactID.iid, type: "6A", format: .uint8, perms: [.read, .events],
                    value: faultContact(false), minValue: 0, maxValue: 1
                ),
                .string(iid: 15, type: "23", faultSensorName),
            ]))
        }
        return HAPAccessoryDatabase(accessories: [
            HAPAccessory(aid: lightLevelID.aid, services: services),
        ])
    }

    /// Value of the status sensor's Contact Sensor State.
    public static func faultContact(_ isFault: Bool) -> HAPValue {
        .int(isFault ? 1 : 0)
    }

    /// Clamps a lux value to the valid HAP range for the light level characteristic.
    public static func lightLevel(lux: Double) -> HAPValue {
        .float(min(max(lux, minimumLux), maximumLux))
    }
}
