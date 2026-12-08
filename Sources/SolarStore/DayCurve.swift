import Foundation
import HoymilesKit

/// One day of AC power samples in 0.1 W, independent of the DTU wire format.
public struct DayCurve: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public var date: Date
        /// AC power in watts.
        public var power: Double

        public init(date: Date, power: Double) {
            self.date = date
            self.power = power
        }
    }

    /// Time of the first sample.
    public var start: Date
    public var stepSeconds: Int
    /// One value per step in 0.1 W.
    public var deciwatts: [UInt16]
    public var dailyEnergyWh: Int
    /// Lifetime energy of the inverter.
    public var totalEnergyWh: Int

    public init(start: Date, stepSeconds: Int, deciwatts: [UInt16], dailyEnergyWh: Int, totalEnergyWh: Int) {
        self.start = start
        self.stepSeconds = stepSeconds
        self.deciwatts = deciwatts
        self.dailyEnergyWh = dailyEnergyWh
        self.totalEnergyWh = totalEnergyWh
    }

    public var peakDeciwatts: Int { Int(deciwatts.max() ?? 0) }

    /// Time of the last sample, or `start` for an empty curve.
    public var end: Date {
        start.addingTimeInterval(TimeInterval(stepSeconds * max(deciwatts.count - 1, 0)))
    }

    public var samples: [Sample] {
        deciwatts.enumerated().map { index, value in
            Sample(date: start.addingTimeInterval(TimeInterval(index * stepSeconds)), power: Double(value) / 10)
        }
    }
}

extension DayCurve {
    /// Negative raw values (never seen, but the wire type is signed) are clamped to 0.
    public init(_ histPower: HistPower) {
        self.init(
            start: Date(timeIntervalSince1970: TimeInterval(histPower.absoluteStart)),
            stepSeconds: Int(histPower.stepTime),
            deciwatts: histPower.powerArrayRaw.map { UInt16(clamping: $0) },
            dailyEnergyWh: Int(histPower.dailyEnergy),
            totalEnergyWh: Int(histPower.totalEnergy)
        )
    }
}

// MARK: - Storage format

extension DayCurve {
    /// UInt16 little-endian, 2 bytes per sample.
    static func encode(_ values: [UInt16]) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values {
            data.append(UInt8(truncatingIfNeeded: value))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        return data
    }

    /// A trailing odd byte is ignored.
    static func decode(_ data: Data) -> [UInt16] {
        let bytes = Array(data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
    }
}
