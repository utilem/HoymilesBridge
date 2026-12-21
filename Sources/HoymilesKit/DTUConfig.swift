import Foundation

// Message definitions mirror GetConfig.proto and SetConfig.proto from
// hoymiles-wifi. As usual the names are swapped: the requests are called
// `GetConfigResDTO`/`SetConfigResDTO`, the responses `GetConfigReqDTO`/
// `SetConfigReqDTO`. Changing the Wi-Fi is a read-modify-write: SetConfig
// carries most GetConfig fields, but under different field numbers.

/// Request payload (`GetConfigResDTO`).
struct ConfigRequest {
    var offset: Int32 = 28_800  // 1  constant used by the official app
    var time: UInt32            // 2  unix time

    init(date: Date = Date()) {
        self.time = UInt32(truncatingIfNeeded: Int(date.timeIntervalSince1970))
    }

    func serialized() -> Data {
        var w = ProtoWriter()
        w.int32(1, offset)
        w.uint32(2, time)
        return w.data
    }
}

/// Network modes of `netmode_select`.
public enum NetworkMode: Int32, Sendable {
    case wifi = 1
    case sim = 2
    case lan = 3
}

/// Response payload (`GetConfigReqDTO`): the DTU's network and server settings.
///
/// The raw fields are kept so they can be written back unchanged with SetConfig.
/// Secrets are only available as raw bytes via `secrets`, for explicit display.
public struct DTUConfiguration: Sendable, Equatable {
    var integers: [Int: Int32] = [:]
    var strings: [Int: [UInt8]] = [:]

    init(protobuf bytes: [UInt8]) throws {
        var reader = ProtoReader(bytes)
        while let (field, value) = try reader.next() {
            switch value {
            case .varint:
                integers[field] = value.int32
            case .lengthDelimited(let bytes):
                strings[field] = bytes
            default:
                break
            }
        }
    }

    private func string(_ field: Int) -> String {
        String(decoding: strings[field] ?? [], as: UTF8.self)
    }

    private func address(_ fields: ClosedRange<Int>) -> String {
        fields.map { String(UInt8(truncatingIfNeeded: integers[$0] ?? 0)) }.joined(separator: ".")
    }

    private func mac(_ fields: [Int]) -> String {
        fields.map { String(format: "%02X", UInt8(truncatingIfNeeded: integers[$0] ?? 0)) }.joined(separator: ":")
    }

    public var networkModeRaw: Int32 { integers[8] ?? 0 }
    public var networkMode: NetworkMode? { NetworkMode(rawValue: networkModeRaw) }
    public var wifiSSID: String { string(16) }
    /// Raw signal value; the unit is undocumented (the HMS-W-2T reports positive numbers).
    public var wifiRSSI: Int32 { integers[11] ?? 0 }
    // DHCP, static address and `macAddress` belong to the wired interface
    // (DTU-Pro); in Wi-Fi mode they are unused (all zero on the HMS-W-2T).
    public var dhcpEnabled: Bool { (integers[26] ?? 0) != 0 }
    public var ipAddress: String { address(27...30) }
    public var subnetMask: String { address(31...34) }
    public var defaultGateway: String { address(35...38) }
    public var wifiIPAddress: String { address(48...51) }
    public var macAddress: String { mac([22, 23, 24, 25, 52, 53]) }
    public var wifiMACAddress: String { mac(Array(54...59)) }
    public var serverDomainName: String { string(18) }
    public var serverPort: Int32 { integers[12] ?? 0 }
    public var serverSendTime: Int32 { integers[10] ?? 0 }
    public var dtuSerialNumber: String { string(20) }
    public var accessPointSSID: String { string(61) }

    /// Raw bytes of the stored passwords. Only for showing them on explicit request:
    /// the access point password read back here may differ from the one on the
    /// device label (it might be encoded), so it is not known how the DTU uses it.
    public struct Secrets: Sendable {
        public var wifiPassword: [UInt8]
        public var accessPointPassword: [UInt8]
    }

    public var secrets: Secrets {
        Secrets(wifiPassword: strings[17] ?? [], accessPointPassword: strings[62] ?? [])
    }

    /// A copy that makes the DTU join the given Wi-Fi network.
    ///
    /// The access point password is set explicitly instead of writing back the
    /// value read: after a setup the DTU reports it as 20 opaque bytes, and writing
    /// those back made them the literal new password, locking the access point.
    func joiningWiFi(ssid: String, password: String, accessPointPassword: String) -> DTUConfiguration {
        var copy = self
        copy.integers[8] = NetworkMode.wifi.rawValue
        copy.strings[16] = Array(ssid.utf8)
        copy.strings[17] = Array(password.utf8)
        copy.strings[62] = Array(accessPointPassword.utf8)
        return copy
    }
}

/// Request payload (`SetConfigResDTO`), built from a `DTUConfiguration` like
/// `initialize_set_config` in hoymiles-wifi does.
struct SetConfigRequest {
    var configuration: DTUConfiguration
    var offset: Int32 = 28_800  // 1
    var time: UInt32            // 2
    var appPage: Int32 = 1      // 50

    /// GetConfig field number → SetConfig field number, ordered by the latter.
    /// Read-only GetConfig fields (RSSI, Wi-Fi IP/MAC, IMEI, …) have no counterpart.
    static let fieldMap: [(get: Int, set: Int)] =
        (3...10).map { ($0, $0) }                // lock_password … server_send_time
        + (12...38).map { ($0, $0 - 1) }         // serverport … default_gateway_3
        + (40...47).map { ($0, $0 - 2) }         // apn_name … cable_dns_3
        + [(52, 46), (53, 47), (61, 48), (62, 49)] // mac_4, mac_5, dtu_ap_ssid, dtu_ap_pass

    init(configuration: DTUConfiguration, date: Date = Date()) {
        self.configuration = configuration
        self.time = UInt32(truncatingIfNeeded: Int(date.timeIntervalSince1970))
    }

    func serialized() -> Data {
        var w = ProtoWriter()
        w.int32(1, offset)
        w.uint32(2, time)
        for (get, set) in Self.fieldMap {
            if let value = configuration.integers[get] {
                w.int32(set, value)
            } else if let value = configuration.strings[get] {
                w.bytes(set, Data(value))
            }
        }
        w.int32(50, appPage)
        return w.data
    }
}

/// Response payload (`SetConfigReqDTO`).
struct SetConfigResult {
    var errorCode: Int32 = 0    // 3

    init(protobuf bytes: [UInt8]) throws {
        var reader = ProtoReader(bytes)
        while let (field, value) = try reader.next() {
            if field == 3 { errorCode = value.int32 }
        }
    }
}
