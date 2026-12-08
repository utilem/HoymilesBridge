import Foundation

// Message definitions mirror RealDataNew.proto from hoymiles-wifi.
// Field numbers are noted next to each property.
//
// Naming is confusing in the original: the *request* the app sends is
// called `RealDataNewResDTO`, the *response* is `RealDataNewReqDTO`.

/// Request payload (`RealDataNewResDTO`).
struct RealDataNewRequest {
    var timeString: String      // 1  "yyyy-MM-dd HH:mm:ss", local time
    var page: Int32 = 0         // 2  cp – page index when ap > 1
    var errorCode: Int32 = 0    // 3
    var offset: Int32 = 28_800  // 4  constant used by the official app
    var time: Int32             // 5  unix time

    init(date: Date = Date(), page: Int32 = 0) {
        self.timeString = Self.formatter.string(from: date)
        self.time = Int32(truncatingIfNeeded: Int(date.timeIntervalSince1970))
        self.page = page
    }

    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    func serialized() -> Data {
        var w = ProtoWriter()
        w.bytes(1, Data(timeString.utf8))
        w.int32(2, page)
        w.int32(3, errorCode)
        w.int32(4, offset)
        w.int32(5, time)
        return w.data
    }
}

/// Response payload (`RealDataNewReqDTO`). Raw integer values as sent by
/// the DTU; use the computed properties for scaled physical units.
public struct RealDataNew: Sendable, Equatable {
    public var deviceSerialNumber = ""      // 1
    public var timestamp: Int32 = 0         // 2
    public var pageCount: Int32 = 0         // 3  ap
    public var page: Int32 = 0              // 4  cp
    public var firmwareVersion: Int32 = 0   // 5
    public var inverters: [Inverter] = []   // 9  sgs_data (single-phase inverters)
    public var pvPorts: [PVPort] = []       // 11 pv_data
    public var dtuPowerRaw: UInt64 = 0      // 12 0.1 W
    public var dtuDailyEnergy: UInt64 = 0   // 13 Wh

    /// Total AC output power in watts.
    public var power: Double { Double(dtuPowerRaw) / 10 }

    public init() {}

    init(protobuf bytes: [UInt8]) throws {
        var r = ProtoReader(bytes)
        while let (field, value) = try r.next() {
            switch field {
            case 1: deviceSerialNumber = value.string
            case 2: timestamp = value.int32
            case 3: pageCount = value.int32
            case 4: page = value.int32
            case 5: firmwareVersion = value.int32
            case 9: inverters.append(try Inverter(protobuf: value.bytes))
            case 11: pvPorts.append(try PVPort(protobuf: value.bytes))
            case 12: dtuPowerRaw = value.uint64
            case 13: dtuDailyEnergy = value.uint64
            default: break // meter, rsd, tgs, rp data: not needed for HMS-W-2T
            }
        }
    }

    /// Combine additional pages (when `pageCount > 1`).
    mutating func merge(_ other: RealDataNew) {
        inverters += other.inverters
        pvPorts += other.pvPorts
    }
}

extension RealDataNew {
    /// One microinverter (`SGSMO`).
    public struct Inverter: Sendable, Equatable {
        public var serialNumber: Int64 = 0      // 1
        public var firmwareVersion: Int32 = 0   // 2
        public var voltageRaw: Int32 = 0        // 3  0.1 V
        public var frequencyRaw: Int32 = 0      // 4  0.01 Hz
        public var activePowerRaw: Int32 = 0    // 5  0.1 W
        public var reactivePowerRaw: Int32 = 0  // 6  0.1 var
        public var currentRaw: Int32 = 0        // 7  0.01 A
        public var powerFactorRaw: Int32 = 0    // 8  0.001
        public var temperatureRaw: Int32 = 0    // 9  0.1 °C
        public var warningNumber: Int32 = 0     // 10
        public var linkStatus: Int32 = 0        // 12
        public var powerLimitRaw: Int32 = 0     // 13

        public var voltage: Double { Double(voltageRaw) / 10 }
        public var frequency: Double { Double(frequencyRaw) / 100 }
        public var activePower: Double { Double(activePowerRaw) / 10 }
        public var current: Double { Double(currentRaw) / 100 }
        public var powerFactor: Double { Double(powerFactorRaw) / 1000 }
        public var temperature: Double { Double(temperatureRaw) / 10 }

        init(protobuf bytes: [UInt8]) throws {
            var r = ProtoReader(bytes)
            while let (field, value) = try r.next() {
                switch field {
                case 1: serialNumber = value.int64
                case 2: firmwareVersion = value.int32
                case 3: voltageRaw = value.int32
                case 4: frequencyRaw = value.int32
                case 5: activePowerRaw = value.int32
                case 6: reactivePowerRaw = value.int32
                case 7: currentRaw = value.int32
                case 8: powerFactorRaw = value.int32
                case 9: temperatureRaw = value.int32
                case 10: warningNumber = value.int32
                case 12: linkStatus = value.int32
                case 13: powerLimitRaw = value.int32
                default: break
                }
            }
        }
    }

    /// One DC input / solar panel (`PvMO`).
    public struct PVPort: Sendable, Equatable {
        public var serialNumber: Int64 = 0  // 1
        public var port: Int32 = 0          // 2
        public var voltageRaw: Int32 = 0    // 3  0.1 V
        public var currentRaw: Int32 = 0    // 4  0.01 A
        public var powerRaw: Int32 = 0      // 5  0.1 W
        public var energyTotal: Int32 = 0   // 6  Wh
        public var energyDaily: Int32 = 0   // 7  Wh
        public var errorCode: Int32 = 0     // 8

        public var voltage: Double { Double(voltageRaw) / 10 }
        public var current: Double { Double(currentRaw) / 100 }
        public var power: Double { Double(powerRaw) / 10 }

        init(protobuf bytes: [UInt8]) throws {
            var r = ProtoReader(bytes)
            while let (field, value) = try r.next() {
                switch field {
                case 1: serialNumber = value.int64
                case 2: port = value.int32
                case 3: voltageRaw = value.int32
                case 4: currentRaw = value.int32
                case 5: powerRaw = value.int32
                case 6: energyTotal = value.int32
                case 7: energyDaily = value.int32
                case 8: errorCode = value.int32
                default: break
                }
            }
        }
    }
}
