import Foundation

// Message definitions mirror AppGetHistPower.proto from hoymiles-wifi.
// Field numbers are noted next to each property. As with RealDataNew, the
// request is called `AppGetHistPowerResDTO`, the response `AppGetHistPowerReqDTO`.

/// Request payload (`AppGetHistPowerResDTO`).
struct HistPowerRequest {
    var page: Int32 = 0             // 1  cp – page index when ap > 1
    var offset: Int32 = 28_800      // 2  constant used by the official app
    var requestedTime: UInt32       // 3  unix time
    var requestedDay: UInt32 = 0    // 4  0 = today

    init(date: Date = Date(), page: Int32 = 0, requestedDay: UInt32 = 0) {
        self.requestedTime = UInt32(truncatingIfNeeded: Int(date.timeIntervalSince1970))
        self.page = page
        self.requestedDay = requestedDay
    }

    func serialized() -> Data {
        var w = ProtoWriter()
        w.int32(1, page)
        w.int32(2, offset)
        w.uint32(3, requestedTime)
        w.uint32(4, requestedDay)
        return w.data
    }
}

/// Response payload (`AppGetHistPowerReqDTO`): today's power curve with one
/// value every `stepTime` seconds, starting at `absoluteStart`.
public struct HistPower: Sendable, Equatable {
    public var serialNumber: Int64 = 0      // 1
    public var pageCount: Int32 = 0         // 2  ap
    public var page: Int32 = 0              // 3  cp
    public var offset: Int32 = 0            // 4
    public var requestTime: UInt32 = 0      // 5  unix time
    public var startTime: UInt32 = 0        // 6
    public var longTermStart: UInt32 = 0    // 7
    public var absoluteStart: UInt32 = 0    // 8  unix time of the first sample
    public var stepTime: UInt32 = 0         // 9  seconds between samples
    public var relativePowerRaw: UInt32 = 0 // 10 0.1 W, equals the last sample
    public var totalEnergy: UInt32 = 0      // 11 Wh
    public var dailyEnergy: UInt32 = 0      // 12 Wh
    public var powerArrayRaw: [Int32] = []  // 13 0.1 W
    public var warningNumber: UInt32 = 0    // 14

    public struct Sample: Sendable, Equatable {
        public var date: Date
        /// AC power in watts.
        public var power: Double
    }

    /// Current power in watts.
    public var relativePower: Double { Double(relativePowerRaw) / 10 }

    /// The curve on a time axis: sample `i` is at `absoluteStart + i · stepTime`.
    public var samples: [Sample] {
        let start = Date(timeIntervalSince1970: TimeInterval(absoluteStart))
        let step = TimeInterval(stepTime)
        return powerArrayRaw.enumerated().map { index, raw in
            Sample(date: start.addingTimeInterval(Double(index) * step), power: Double(raw) / 10)
        }
    }

    public init() {}

    init(protobuf bytes: [UInt8]) throws {
        var r = ProtoReader(bytes)
        while let (field, value) = try r.next() {
            switch field {
            case 1: serialNumber = value.int64
            case 2: pageCount = value.int32
            case 3: page = value.int32
            case 4: offset = value.int32
            case 5: requestTime = UInt32(truncatingIfNeeded: value.uint64)
            case 6: startTime = UInt32(truncatingIfNeeded: value.uint64)
            case 7: longTermStart = UInt32(truncatingIfNeeded: value.uint64)
            case 8: absoluteStart = UInt32(truncatingIfNeeded: value.uint64)
            case 9: stepTime = UInt32(truncatingIfNeeded: value.uint64)
            case 10: relativePowerRaw = UInt32(truncatingIfNeeded: value.uint64)
            case 11: totalEnergy = UInt32(truncatingIfNeeded: value.uint64)
            case 12: dailyEnergy = UInt32(truncatingIfNeeded: value.uint64)
            case 13: powerArrayRaw += try value.int32s()
            case 14: warningNumber = UInt32(truncatingIfNeeded: value.uint64)
            default: break
            }
        }
    }

    /// Combine additional pages (when `pageCount > 1`). The time axis of the
    /// first page is kept, like hoymiles-wifi does.
    mutating func merge(_ other: HistPower) {
        powerArrayRaw += other.powerArrayRaw
    }
}
