import CoreLocation
import ServiceManagement
import SolarUI
import SwiftUI

/// Rarely changed options, shown in the app's Settings window.
struct SettingsView: View {
    let service: BridgeService
    
    @State private var hostDraft = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
#if WEATHERKIT
    @AppStorage("showsWeather") private var showsWeather = true
    @State private var latitude: Double?
    @State private var longitude: Double?
    @State private var isLocating = false
    @State private var locationError: LocalizedStringResource?
#endif

    var body: some View {
        Form {
            Section {
                TextField("DTU address", text: $hostDraft, prompt: Text("IP address"))
                    .onSubmit(applyHost)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        setLaunchAtLogin(enabled)
                    }
                if let loginItemError {
                    Text(loginItemError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
#if WEATHERKIT
            weatherSection
#endif
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            hostDraft = service.host
            launchAtLogin = SMAppService.mainApp.status == .enabled
#if WEATHERKIT
            let location = PlantLocation.stored
            latitude = location?.latitude
            longitude = location?.longitude
#endif
        }
        .onDisappear {
            applyHost()
#if WEATHERKIT
            applyLocation()
#endif
        }
    }
    
#if WEATHERKIT
    private var weatherSection: some View {
        Section {
            Toggle("Show weather forecast", isOn: $showsWeather)
            TextField("Latitude", value: $latitude, format: .number.precision(.fractionLength(0...5)), prompt: Text(verbatim: "52.52"))
                .onSubmit(applyLocation)
            TextField("Longitude", value: $longitude, format: .number.precision(.fractionLength(0...5)), prompt: Text(verbatim: "13.405"))
                .onSubmit(applyLocation)
            HStack {
                if let locationError {
                    Text(locationError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isLocating {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Use Current Location") {
                    Task { await useCurrentLocation() }
                }
                .disabled(isLocating)
            }
        } header: {
            Text("Weather")
        } footer: {
            Text("Location of the solar plant. Apple Weather cloud cover is shown behind today's power curve; the location is shared with the iPhone via iCloud.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
    
    private func applyLocation() {
        guard let latitude, let longitude else {
            if latitude == nil, longitude == nil { PlantLocation.store(nil) }
            return
        }
        let location = PlantLocation(latitude: latitude, longitude: longitude)
        if location.isValid, location != PlantLocation.stored { PlantLocation.store(location) }
    }

    /// Asks Core Location once for the Mac's position; the Mac mini stands next to the plant.
    private func useCurrentLocation() async {
        isLocating = true
        locationError = nil
        defer { isLocating = false }
        switch await Self.currentCoordinate() {
        case .found(let coordinate):
            // Three decimals (~100 m) are plenty for a weather forecast.
            latitude = (coordinate.latitude * 1000).rounded() / 1000
            longitude = (coordinate.longitude * 1000).rounded() / 1000
            applyLocation()
        case .denied:
            locationError = "Location access denied – allow SolarBar in System Settings › Privacy & Security › Location Services."
        case .unavailable:
            locationError = "Location currently unavailable."
        }
    }

    private enum LocationResult {
        case found(CLLocationCoordinate2D)
        case denied
        case unavailable
    }

    /// The first location fix, or `.unavailable` after 20 seconds.
    private static func currentCoordinate() async -> LocationResult {
        // CLServiceSession is unavailable on macOS; the manager has to live until the fix arrives.
        let manager = CLLocationManager()
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        defer { withExtendedLifetime(manager) {} }
        return await withTaskGroup(of: LocationResult.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location { return .found(location.coordinate) }
                        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                            return .denied
                        }
                    }
                } catch {}
                return .unavailable
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(20))
                return .unavailable
            }
            let result = await group.next() ?? .unavailable
            group.cancelAll()
            return result
        }
    }
#endif
    
    private func applyHost() {
        let host = hostDraft.trimmingCharacters(in: .whitespaces)
        if !host.isEmpty, host != service.host { service.host = host }
    }
    
    private func setLaunchAtLogin(_ enabled: Bool) {
        let isEnabled = SMAppService.mainApp.status == .enabled
        guard enabled != isEnabled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            launchAtLogin = isEnabled
        }
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
