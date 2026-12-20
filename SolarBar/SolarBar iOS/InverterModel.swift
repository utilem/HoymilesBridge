import Foundation
import HoymilesKit
import Observation
import SolarUI

/// Reads device information and network settings directly from the DTU in the
/// local network. Only on demand (opening the sheet, pull to refresh), so it
/// hardly competes with SolarBar's polling.
@MainActor @Observable
final class InverterModel {
    enum AddressSource {
        case mac, scan, manual
    }

    private(set) var host: String
    private(set) var source: AddressSource?
    private(set) var information: DeviceInformation?
    private(set) var configuration: DTUConfiguration?
    private(set) var isLoading = false
    private(set) var isScanning = false
    private(set) var errorMessage: LocalizedStringResource?

    /// Set by a scan or by hand on this iPhone; wins over the Mac's address.
    private static let localHostKey = "dtuHost"

    init() {
        if let local = UserDefaults.standard.string(forKey: Self.localHostKey), !local.isEmpty {
            host = local
            source = .manual
        } else if let shared = SharedDTUAddress.value {
            host = shared
            source = .mac
        } else {
            host = ""
        }
    }

    /// The Mac's address, when a search found the DTU somewhere else
    /// (then SolarBar polls the wrong address, too).
    var outdatedMacHost: String? {
        guard source == .scan, let shared = SharedDTUAddress.value, shared != host else { return nil }
        return shared
    }

    /// Loads from the known address. Without one, or when it does not answer,
    /// the local network is searched (the address rarely changes, so not on every load).
    func load(searchOnFailure: Bool = true) async {
        guard !host.isEmpty else {
            await scan()
            return
        }
        isLoading = true
        defer { isLoading = false }

        let client = DTUClient(host: host, timeout: .seconds(5))
        do {
            information = try await Self.retrying { try await client.information() }
            configuration = try await Self.retrying { try await client.configuration() }
            errorMessage = nil
        } catch {
            if searchOnFailure {
                isLoading = false
                await scan()
            } else {
                errorMessage = "The inverter did not answer at \(host). It is offline without sunlight."
            }
        }
    }

    func scan() async {
        isScanning = true
        defer { isScanning = false }

        let networks = DTUScanner.localNetworks()
        guard !networks.isEmpty else {
            clearValues()
            errorMessage = "Not connected to a Wi-Fi network."
            return
        }
        for network in networks {
            if let hit = await DTUScanner.scan(network).found.first {
                use(hit.host, source: .scan)
                information = hit.information
                await load(searchOnFailure: false)
                return
            }
        }
        clearValues()
        errorMessage = "No inverter found in the local network. It is offline without sunlight."
    }

    /// No automatic search here: it would silently replace the entered address.
    func setManualHost(_ newHost: String) async {
        let trimmed = newHost.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != host else { return }
        use(trimmed, source: .manual)
        clearValues()
        await load(searchOnFailure: false)
    }

    /// Takes over the address the Wi-Fi setup found the DTU at.
    func adoptSetupResult(host newHost: String) async {
        use(newHost, source: .scan)
        clearValues()
        errorMessage = nil
        await load(searchOnFailure: false)
    }

    /// Values from an address that no longer answers would look current.
    private func clearValues() {
        information = nil
        configuration = nil
    }

    private func use(_ newHost: String, source: AddressSource) {
        host = newHost
        self.source = source
        UserDefaults.standard.set(newHost, forKey: Self.localHostKey)
    }

    /// One retry: the DTU serves one connection at a time and may be busy with SolarBar.
    private static func retrying<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            try await Task.sleep(for: .seconds(2))
            return try await operation()
        }
    }
}
