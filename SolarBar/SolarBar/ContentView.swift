import AppKit
import HoymilesKit
import SolarStore
import SolarUI
import SwiftUI

struct ContentView: View {
    let service: BridgeService
    
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showsDetails") private var showsDetails = false
#if WEATHERKIT
    @AppStorage("showsWeather") private var showsWeather = true
    @State private var weather = WeatherForecastService()
#endif
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            today
            if let data = service.realData {
                Divider()
                let inverter = data.inverters.first
                LivePortsView(
                    ports: LiveSnapshot.ports(of: data), temperature: inverter?.temperature,
                    gridVoltage: inverter?.voltage, gridFrequency: inverter?.frequency
                )
            }
            Divider()
            DisclosureGroup(isExpanded: $showsDetails) {
                details
                    .padding(.top, 4)
            } label: {
                // On macOS only the chevron toggles by default; make the whole row clickable.
                Text("Details")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture {
                        withAnimation { showsDetails.toggle() }
                    }
            }
            if let setupCode = service.setupCode {
                Divider()
                ValueRow("HomeKit setup code") {
                    Text(setupCode)
                        .monospaced()
                        .textSelection(.enabled)
                }
            }
            if service.host.isEmpty {
                Divider()
                HStack {
                    Label("No DTU address set", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Settings…", action: showSettings)
                }
                .font(.callout)
            }
            if let error = service.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Divider()
            footer
        }
        .padding()
        .frame(width: 340)
    }
    
    private var header: some View {
        HStack {
            Text("Balcony Solar")
                .font(.headline)
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "circle.fill")
                    .foregroundStyle(statusColor)
                Text(statusText)
                if let lastUpdate = service.lastUpdate {
                    Text(verbatim: "· \(lastUpdate.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                        .help("Last update")
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }
    
    private var today: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(service.power.map { SolarFormat.format($0, digits: 1, unit: "W") } ?? "–")
                    .font(.title.weight(.semibold))
                Spacer()
                Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 2) {
                    GridRow {
                        Text("Today")
                            .foregroundStyle(.secondary)
                        Text(energy(service.dailyEnergyWh, digits: 2))
                            .fontWeight(.medium)
                    }
                    GridRow {
                        Text("Lifetime")
                            .foregroundStyle(.secondary)
                        Text(energy(service.totalEnergyWh, digits: 1))
                    }
                }
                .font(.callout)
            }
            .monospacedDigit()
            PowerCurveChart(samples: service.todaySamples, forecast: forecast)
                .frame(height: forecast.isEmpty ? 120 : 140)
#if WEATHERKIT
            if !forecast.isEmpty {
                WeatherAttributionView(service: weather)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
#endif
        }
#if WEATHERKIT
        // Runs each time the popover opens; the service caches for 30 minutes.
        .task(id: showsWeather) {
            if showsWeather { await weather.refresh() }
        }
#endif
    }
    
    private var forecast: [ForecastHour] {
#if WEATHERKIT
        showsWeather ? weather.hours : []
#else
        []
#endif
    }
    
    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            ValueRow("HomeKit") {
                Text(service.isHomeKitRunning ? (service.setupCode == nil ? "Paired" : "Not paired") : "Stopped")
            }
            ValueRow("Curve stored") {
                Text(service.lastHistoryFetch.map { $0.formatted(date: .omitted, time: .shortened) } ?? "–")
            }
            if let info = service.deviceInformation {
                ValueRow("DTU firmware") {
                    Text(info.dtu.softwareVersion)
                }
                .help("Serial number \(info.dtuSerialNumber), hardware \(info.dtu.hardwareVersion)")
                ForEach(info.inverters, id: \.serialNumber) { inverter in
                    ValueRow("Inverter firmware") {
                        Text(inverter.softwareVersion)
                    }
                    .help("Serial number \(inverter.serialNumberHex), hardware \(inverter.hardwareVersion)")
                }
            }
        }
        .font(.callout)
        .monospacedDigit()
    }
    
    private var footer: some View {
        HStack {
            Button("History…") {
                openWindow(id: HistoryView.windowID)
                NSApplication.shared.activate()
            }
            Spacer()
            Menu {
                Button("Settings…", action: showSettings)
                    .keyboardShortcut(",")
                Divider()
                Button("Quit SolarBar") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Options")
        }
    }
    
    /// A menu bar app has to be active before the window opens, otherwise the Settings window
    /// stays behind the frontmost app; closing the popover hands the focus over to it.
    private func showSettings() {
        dismiss()
        NSApplication.shared.activate()
        openSettings()
    }
    
    private var statusText: LocalizedStringKey {
        switch service.dtuStatus {
        case .connecting: "Connecting"
        case .online: "Online"
        case .offline: "Offline"
        }
    }
    
    private var statusColor: Color {
        switch service.dtuStatus {
        case .connecting: .orange
        case .online: .green
        case .offline: .secondary
        }
    }
    
    private func energy(_ wattHours: Int?, digits: Int) -> String {
        wattHours.map { SolarFormat.format(Double($0) / 1000, digits: digits, unit: "kWh") } ?? "–"
    }
}

/// Label on the leading edge, value right-aligned and secondary.
struct ValueRow<Value: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let value: Value

    init(_ label: LocalizedStringKey, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            value
                .foregroundStyle(.secondary)
        }
    }
}
