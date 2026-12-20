import Foundation
import HoymilesKit

/// Unless `all` is set, the scan stops at the first DTU instead of waiting for
/// the timeouts of the remaining addresses.
func scanForDTUs(prefix: String?, all: Bool) async -> Int32 {
    let networks: [DTUScanner.Network]
    if let prefix {
        guard let network = DTUScanner.Network(prefix: prefix) else {
            print("Error: expected a network prefix like 192.168.178")
            return 64
        }
        networks = [network]
    } else {
        networks = DTUScanner.localNetworks()
    }
    guard !networks.isEmpty else {
        print("Error: no active IPv4 network found.")
        return 1
    }

    var found = 0
    var silent: [String] = []
    for network in networks where all || found == 0 {
        print("Scanning \(network.hosts.count) addresses on \(network) for port 10081 …")
        let result = await DTUScanner.scan(network, stopAtFirst: !all)
        for hit in result.found {
            let info = hit.information
            print("Found DTU \(info.dtuSerialNumber) at \(hit.host)"
                  + "  (firmware \(info.dtu.softwareVersion), \(info.deviceCount) inverter(s))")
        }
        found += result.found.count
        silent += result.silent
    }

    if found == 0, !silent.isEmpty {
        print("Port 10081 is open but nothing answered at: \(silent.joined(separator: ", "))")
        print("A DTU that is busy (e.g. polled by SolarBar at the same moment) may not answer; try again")
        print("or check with: hoymiles <address> info")
        return 1
    }
    if found == 0 {
        print("No DTU found. It is offline without sunlight; on the DTU's own access point its address")
        print("is the router (usually 10.10.100.254).")
        return 1
    }
    return 0
}
