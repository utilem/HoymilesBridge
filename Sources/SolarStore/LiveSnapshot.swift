import Foundation
import HoymilesKit

/// Live state pushed by SolarBar on the Mac to the iPhone app in the local network
/// (Bonjour service `_solarbar._tcp`), so the iPhone does not have to wait for CloudKit.
public struct LiveSnapshot: Codable, Sendable, Equatable {
    public static let serviceType = "_solarbar._tcp"

    /// Time of the reading.
    public var date: Date
    public var isOnline: Bool
    /// AC power in watts.
    public var power: Double
    public var dailyEnergyWh: Int
    public var totalEnergyWh: Int?
    public var temperature: Double?
    public var gridVoltage: Double?
    public var gridFrequency: Double?
    public var ports: [Port]
    /// Today's curve as known to the Mac (stored curve plus live readings since the last fetch),
    /// as parallel arrays to keep the message small.
    public var curveTimes: [UInt32]
    public var curveDeciwatts: [UInt16]

    public struct Port: Codable, Sendable, Equatable {
        public var port: Int
        public var power: Double
        public var voltage: Double
        public var current: Double
        public var dailyEnergyWh: Int
    }

    // MARK: Wire format: 4-byte big-endian length, then the JSON-encoded snapshot

    public static let headerLength = 4
    /// Upper bound for a sane message (a full day of samples is far below).
    public static let maximumMessageLength = 1 << 20

    public func framed() throws -> Data {
        let body = try JSONEncoder().encode(self)
        let length = UInt32(body.count)
        return Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: length >> $0) }) + body
    }

    /// Body length announced by a header, `nil` if it is out of range.
    public static func messageLength(header: Data) -> Int? {
        guard header.count == headerLength else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return (1...maximumMessageLength).contains(length) ? length : nil
    }

    public static func decode(body: Data) throws -> LiveSnapshot {
        try JSONDecoder().decode(LiveSnapshot.self, from: body)
    }

    public var samples: [DayCurve.Sample] {
        zip(curveTimes, curveDeciwatts).map { time, deciwatts in
            DayCurve.Sample(date: Date(timeIntervalSince1970: TimeInterval(time)), power: Double(deciwatts) / 10)
        }
    }

    /// `realData` is the last live reading, `nil` while the DTU is offline.
    public init(
        date: Date, isOnline: Bool, power: Double, dailyEnergyWh: Int, totalEnergyWh: Int?,
        realData: RealDataNew?, samples: [DayCurve.Sample]
    ) {
        self.date = date
        self.isOnline = isOnline
        self.power = power
        self.dailyEnergyWh = dailyEnergyWh
        self.totalEnergyWh = totalEnergyWh
        let inverter = realData?.inverters.first
        temperature = inverter?.temperature
        gridVoltage = inverter?.voltage
        gridFrequency = inverter?.frequency
        ports = realData.map(Self.ports(of:)) ?? []
        curveTimes = samples.map { UInt32(clamping: Int($0.date.timeIntervalSince1970)) }
        curveDeciwatts = samples.map { UInt16(clamping: Int(($0.power * 10).rounded())) }
    }

    /// The PV ports of a live reading, sorted by port number.
    public static func ports(of realData: RealDataNew) -> [Port] {
        realData.pvPorts.sorted { $0.port < $1.port }.map {
            Port(port: Int($0.port), power: $0.power, voltage: $0.voltage, current: $0.current,
                 dailyEnergyWh: Int($0.energyDaily))
        }
    }
}
