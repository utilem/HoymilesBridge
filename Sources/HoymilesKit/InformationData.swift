import Foundation

// Message definitions mirror APPInfomationData.proto from hoymiles-wifi
// (`app-information-data`, also used by its `get-version-info`).
// `InfomationData.proto` (`get-information-data`) uses the same command but
// numbers the DTU fields from 8 on differently, so only the fields both
// schemas agree on are decoded. As usual, the request is called
// `APPInfoDataResDTO`, the response `APPInfoDataReqDTO`.

/// Request payload (`APPInfoDataResDTO`).
struct InformationRequest {
    var timeString: String      // 1  "yyyy-MM-dd HH:mm:ss", local time
    var offset: Int32 = 28_800  // 2  constant used by the official app
    var page: Int32 = 0         // 3  current_package
    var errorCode: Int32 = 0    // 4
    var time: UInt32            // 5  unix time

    init(date: Date = Date()) {
        self.timeString = RealDataNewRequest.formatter.string(from: date)
        self.time = UInt32(truncatingIfNeeded: Int(date.timeIntervalSince1970))
    }

    func serialized() -> Data {
        var w = ProtoWriter()
        w.bytes(1, Data(timeString.utf8))
        w.int32(2, offset)
        w.int32(3, page)
        w.int32(4, errorCode)
        w.uint32(5, time)
        return w.data
    }
}

/// Response payload (`APPInfoDataReqDTO`): serial numbers and firmware versions
/// of the DTU and the inverters connected to it.
public struct DeviceInformation: Sendable, Equatable {
    public var dtuSerialNumber = ""         // 1
    public var timestamp: UInt32 = 0        // 2
    public var deviceCount: Int32 = 0       // 3
    public var pvCount: Int32 = 0           // 4
    public var pageCount: Int32 = 0         // 5  package_number
    public var page: Int32 = 0              // 6  current_package
    public var dtu = DTU()                  // 8  dtu_info
    public var inverters: [Inverter] = []   // 11 pv_info

    public init() {}

    init(protobuf bytes: [UInt8]) throws {
        var r = ProtoReader(bytes)
        while let (field, value) = try r.next() {
            switch field {
            case 1: dtuSerialNumber = value.string
            case 2: timestamp = UInt32(truncatingIfNeeded: value.uint64)
            case 3: deviceCount = value.int32
            case 4: pvCount = value.int32
            case 5: pageCount = value.int32
            case 6: page = value.int32
            case 8: dtu = try DTU(protobuf: value.bytes)
            case 11: inverters.append(try Inverter(protobuf: value.bytes))
            default: break // meter and repeater info: not present for HMS-W-2T
            }
        }
    }
}

extension DeviceInformation {
    /// The DTU itself (`APPDtuInfoMO`, fields 1–7 only, see above).
    public struct DTU: Sendable, Equatable {
        public var deviceKind: Int32 = 0                // 1
        public var softwareVersionRaw: Int32 = 0        // 2
        public var hardwareVersionRaw: Int32 = 0        // 3
        public var stepTime: Int32 = 0                  // 4
        public var rfHardwareVersionRaw: Int32 = 0      // 5
        public var rfSoftwareVersionRaw: Int32 = 0      // 6
        public var accessModel: Int32 = 0               // 7

        /// e.g. "V00.01.05"
        public var softwareVersion: String { "V" + HoymilesVersion.dtu(softwareVersionRaw) }
        /// e.g. "H00.01.00"
        public var hardwareVersion: String { "H" + HoymilesVersion.dtu(hardwareVersionRaw) }

        public init() {}

        init(protobuf bytes: [UInt8]) throws {
            var r = ProtoReader(bytes)
            while let (field, value) = try r.next() {
                switch field {
                case 1: deviceKind = value.int32
                case 2: softwareVersionRaw = value.int32
                case 3: hardwareVersionRaw = value.int32
                case 4: stepTime = value.int32
                case 5: rfHardwareVersionRaw = value.int32
                case 6: rfSoftwareVersionRaw = value.int32
                case 7: accessModel = value.int32
                default: break
                }
            }
        }
    }

    /// One microinverter (`APPPvInfoMO`).
    public struct Inverter: Sendable, Equatable {
        public var deviceKind: Int32 = 0            // 1
        public var serialNumber: Int64 = 0          // 2
        public var bootloaderVersionRaw: Int32 = 0  // 3  pv_usfw
        public var softwareVersionRaw: Int32 = 0    // 4
        public var hardwarePartNumber: Int32 = 0    // 5
        public var hardwareVersionRaw: Int32 = 0    // 6
        public var gridProfileCode: Int32 = 0       // 7
        public var gridProfileVersion: Int32 = 0    // 8
        public var rfHardwareVersionRaw: Int32 = 0  // 9
        public var rfSoftwareVersionRaw: Int32 = 0  // 10

        /// The serial number as printed on the label (hex digits), e.g. "141293325801".
        public var serialNumberHex: String { String(serialNumber, radix: 16) }
        /// e.g. "V01.00.08"
        public var softwareVersion: String { "V" + HoymilesVersion.inverterSoftware(softwareVersionRaw) }
        /// e.g. "H00.04.00"
        public var hardwareVersion: String { "H" + HoymilesVersion.inverterHardware(hardwareVersionRaw) }

        public init() {}

        init(protobuf bytes: [UInt8]) throws {
            var r = ProtoReader(bytes)
            while let (field, value) = try r.next() {
                switch field {
                case 1: deviceKind = value.int32
                case 2: serialNumber = value.int64
                case 3: bootloaderVersionRaw = value.int32
                case 4: softwareVersionRaw = value.int32
                case 5: hardwarePartNumber = value.int32
                case 6: hardwareVersionRaw = value.int32
                case 7: gridProfileCode = value.int32
                case 8: gridProfileVersion = value.int32
                case 9: rfHardwareVersionRaw = value.int32
                case 10: rfSoftwareVersionRaw = value.int32
                default: break
                }
            }
        }
    }
}

/// Version number encodings, ported from `hoymiles.py` in hoymiles-wifi.
public enum HoymilesVersion {
    /// `generate_dtu_version_string`: 4 bits . 4 bits . 8 bits.
    public static func dtu(_ raw: Int32) -> String {
        join(raw / 4096, (raw / 256) % 16, raw % 256)
    }

    /// `generate_version_string`: 5 bits . 5 bits . 6 bits.
    public static func inverterHardware(_ raw: Int32) -> String {
        join(raw / 2048, (raw / 64) % 32, raw % 64)
    }

    /// `generate_sw_version_string`: decimal digit pairs, e.g. 10008 → "01.00.08".
    public static func inverterSoftware(_ raw: Int32) -> String {
        join(raw / 10_000, (raw % 10_000) / 100, raw % 100)
    }

    private static func join(_ parts: Int32...) -> String {
        parts.map { String(format: "%02d", $0) }.joined(separator: ".")
    }
}
