import SolarStore
import SwiftUI

/// One tile per PV string plus inverter temperature and grid values of the last live reading.
public struct LivePortsView: View {
    let ports: [LiveSnapshot.Port]
    let temperature: Double?
    let gridVoltage: Double?
    let gridFrequency: Double?

    public init(ports: [LiveSnapshot.Port], temperature: Double?, gridVoltage: Double?, gridFrequency: Double?) {
        self.ports = ports
        self.temperature = temperature
        self.gridVoltage = gridVoltage
        self.gridFrequency = gridFrequency
    }

    public init(snapshot: LiveSnapshot) {
        self.init(
            ports: snapshot.ports, temperature: snapshot.temperature,
            gridVoltage: snapshot.gridVoltage, gridFrequency: snapshot.gridFrequency
        )
    }

    public var body: some View {
        let totalPower = ports.reduce(0) { $0 + $1.power }
        VStack(alignment: .leading, spacing: 12) {
            // Not a LazyVGrid: the content-sized macOS menu bar popover would give it no height.
            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                ForEach(Array(stride(from: 0, to: ports.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(ports[start..<min(start + 2, ports.count)], id: \.port) { port in
                            portTile(port, share: totalPower > 0 ? port.power / totalPower : nil)
                        }
                    }
                }
            }
            if temperature != nil || gridVoltage != nil {
                HStack {
                    if let temperature {
                        let value = SolarFormat.format(temperature, digits: 1, unit: "°C")
                        Label(value, systemImage: "thermometer.medium")
                            .accessibilityLabel(Text("Temperature \(value)", bundle: .module))
                            .help(Text("Inverter temperature", bundle: .module))
                    }
                    Spacer()
                    if let gridVoltage, let gridFrequency {
                        let grid = "\(SolarFormat.format(gridVoltage, digits: 1, unit: "V")) · \(SolarFormat.format(gridFrequency, digits: 2, unit: "Hz"))"
                        Label(grid, systemImage: "bolt")
                            .accessibilityLabel(Text("Grid \(grid)", bundle: .module))
                            .help(Text("Grid voltage and frequency", bundle: .module))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    /// One string: power, electrical values, today's yield and its share of the current total power
    /// (an uneven split hints at shading).
    private func portTile(_ port: LiveSnapshot.Port, share: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("PV \(port.port)", bundle: .module)
                Spacer()
                if let share {
                    Text(share, format: .percent.precision(.fractionLength(0)))
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Text(SolarFormat.format(port.power, digits: 0, unit: "W"))
                .font(.title2.weight(.semibold))
            Text(verbatim: "\(SolarFormat.format(port.voltage, digits: 1, unit: "V")) · \(SolarFormat.format(port.current, digits: 2, unit: "A"))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(SolarFormat.format(Double(port.dailyEnergyWh) / 1000, digits: 2, unit: "kWh"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let share {
                ProgressView(value: share)
                    .tint(.orange)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
