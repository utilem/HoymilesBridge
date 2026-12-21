import Foundation
import HoymilesKit
import NetworkExtension
import Observation

/// Joins the DTU's own access point via NEHotspotConfiguration, sends the home
/// Wi-Fi credentials and finds the DTU again in the home network.
@MainActor @Observable
final class WiFiSetupModel {
    enum Phase: Equatable {
        case idle
        case joiningAccessPoint
        case readingConfiguration
        case sendingCredentials
        case searchingHomeNetwork
        case done(host: String)
        case failed(LocalizedStringResource)

        var isRunning: Bool {
            switch self {
            case .idle, .done, .failed: false
            default: true
            }
        }
    }

    private(set) var phase: Phase = .idle

    /// Address of the DTU on its own access point.
    private static let accessPointHost = "10.10.100.254"
    /// All Hoymiles DTU access points seen so far start with "DTU" (e.g. "DTUBI-…").
    private static let accessPointPrefix = "DTU"

    static func isValidPassphrase(_ passphrase: String) -> Bool {
        (8...63).contains(passphrase.utf8.count)
    }

    func run(ssid: String, password: String, accessPointPassword: String) async {
        do {
            phase = .joiningAccessPoint
            let client = DTUClient(host: Self.accessPointHost, timeout: .seconds(5))
            // Joined by hand in Settings: then iOS need not (and sometimes cannot) join again.
            if await !client.acceptsConnections(timeout: .seconds(2)) {
                try await joinAccessPoint(password: accessPointPassword)
            }

            phase = .readingConfiguration
            guard let current = await readConfiguration(client) else {
                leaveAccessPoint(ssid: nil)
                phase = .failed("The inverter's Wi-Fi did not answer. Stand close to the inverter while the sun is shining and try again.")
                return
            }

            phase = .sendingCredentials
            do {
                try await client.setWiFi(ssid: ssid, password: password, accessPointPassword: accessPointPassword)
            } catch DTUError.rejected(let code) {
                leaveAccessPoint(ssid: current.accessPointSSID)
                phase = .failed("The inverter rejected the Wi-Fi settings (error \(Int(code))).")
                return
            } catch {
                // The DTU may switch networks before answering; the search below tells.
            }
            leaveAccessPoint(ssid: current.accessPointSSID)

            phase = .searchingHomeNetwork
            if let host = await findInHomeNetwork(serialNumber: current.dtuSerialNumber) {
                phase = .done(host: host)
            } else {
                phase = .failed("The inverter did not show up in your network. Check the Wi-Fi name and password (2.4 GHz only) and try again.")
            }
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain
                    && error.code == NEHotspotConfigurationError.userDenied.rawValue {
            phase = .idle
        } catch {
            // Shown for diagnosis: NEHotspotConfigurationError codes are otherwise invisible.
            let error = error as NSError
            let detail = "\(error.domain) \(error.code): \(error.localizedDescription)"
            phase = .failed("The iPhone could not join the inverter's Wi-Fi. Stand close to the inverter while the sun is shining and try again. (\(detail))")
        }
    }

    func reset() {
        phase = .idle
    }

    private func joinAccessPoint(password: String) async throws {
        let configuration = password.isEmpty
            ? NEHotspotConfiguration(ssidPrefix: Self.accessPointPrefix)
            : NEHotspotConfiguration(ssidPrefix: Self.accessPointPrefix, passphrase: password, isWEP: false)
        configuration.joinOnce = true
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain
                    && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
            // Already on the DTU's access point.
        }
    }

    /// The iPhone needs a few seconds for DHCP after joining, so this retries for ~20 s.
    private func readConfiguration(_ client: DTUClient) async -> DTUConfiguration? {
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(3)) }
            if let configuration = try? await client.configuration() { return configuration }
        }
        return nil
    }

    /// Without the configuration the iPhone returns to the home Wi-Fi by itself.
    private func leaveAccessPoint(ssid: String?) {
        guard let ssid, !ssid.isEmpty else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }

    /// The DTU needs up to a minute to join; the iPhone first has to leave its access point.
    private func findInHomeNetwork(serialNumber: String) async -> String? {
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            let homeNetworks = DTUScanner.localNetworks().filter {
                DTUScanner.string(fromIPv4: $0.address) != "10.10.100.0"
            }
            for network in homeNetworks {
                if let hit = await DTUScanner.scan(network).found.first,
                   hit.information.dtuSerialNumber == serialNumber {
                    return hit.host
                }
            }
        }
        return nil
    }
}
