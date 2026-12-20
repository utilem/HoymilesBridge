import Foundation
import HoymilesKit

/// An IPv4 network to scan, host byte order.
struct ScanNetwork: Hashable {
    var interface: String
    var network: UInt32
    var mask: UInt32

    var prefixLength: Int { mask.nonzeroBitCount }

    /// All host addresses except network and broadcast address.
    var hosts: [UInt32] {
        let broadcast = network | ~mask
        guard broadcast > network + 1 else { return [] }
        return Array(network + 1..<broadcast)
    }

    var description: String {
        "\(interface) (\(ipv4String(network))/\(prefixLength))"
    }
}

func ipv4String(_ address: UInt32) -> String {
    [24, 16, 8, 0].map { String((address >> $0) & 0xFF) }.joined(separator: ".")
}

/// IPv4 networks of all active, non-loopback, non-point-to-point interfaces.
/// Networks larger than /22 are narrowed to the /24 around the own address.
func localNetworks() -> [ScanNetwork] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }

    var result: [ScanNetwork] = []
    for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let entry = pointer.pointee
        let flags = Int32(entry.ifa_flags)
        guard flags & IFF_UP != 0, flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
              let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
              let netmask = entry.ifa_netmask else { continue }

        let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
        var mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
        guard own >> 16 != 0xA9FE else { continue } // 169.254.x.x link-local
        if mask.nonzeroBitCount < 22 { mask = 0xFFFF_FF00 }

        let network = ScanNetwork(interface: String(cString: entry.ifa_name), network: own & mask, mask: mask)
        if !result.contains(where: { $0.network == network.network && $0.mask == network.mask }) {
            result.append(network)
        }
    }
    return result
}

/// Parses "192.168.178" or "192.168.178.0" as a /24 network.
func scanNetwork(fromPrefix prefix: String) -> ScanNetwork? {
    let parts = prefix.split(separator: ".").map { UInt32($0) }
    guard (3...4).contains(parts.count), parts.allSatisfy({ ($0 ?? 256) < 256 }) else { return nil }
    let octets = parts.compactMap { $0 }
    let network = octets[0] << 24 | octets[1] << 16 | octets[2] << 8
    return ScanNetwork(interface: "given", network: network, mask: 0xFFFF_FF00)
}

enum ProbeResult: Sendable {
    case closed
    case silent(String)
    case dtu(String, DeviceInformation)
}

/// Two stages: a short connection test filters out the many unused addresses,
/// then only open ports get the device information request with a generous
/// timeout and one retry (the DTU's Wi-Fi is slow, and it may be busy with SolarBar).
func probeHost(_ host: String) async -> ProbeResult {
    let client = DTUClient(host: host, timeout: .seconds(5))
    guard await client.acceptsConnections(timeout: .milliseconds(1500)) else { return .closed }
    // Give the DTU a moment to release the test connection; it serves one at a time.
    try? await Task.sleep(for: .milliseconds(500))
    for _ in 0..<2 where !Task.isCancelled {
        if let info = try? await client.information() { return .dtu(host, info) }
    }
    return .silent(host)
}

/// Asks every host for its device information; only DTUs answer with a valid frame.
/// Unless `all` is set, the scan stops at the first DTU instead of waiting for
/// the timeouts of the remaining addresses.
func scanForDTUs(prefix: String?, all: Bool) async -> Int32 {
    let networks: [ScanNetwork]
    if let prefix {
        guard let network = scanNetwork(fromPrefix: prefix) else {
            print("Error: expected a network prefix like 192.168.178")
            return 64
        }
        networks = [network]
    } else {
        networks = localNetworks()
    }
    guard !networks.isEmpty else {
        print("Error: no active IPv4 network found.")
        return 1
    }

    var found = 0
    var silent: [String] = []
    for network in networks where all || found == 0 {
        let hosts = network.hosts
        print("Scanning \(hosts.count) addresses on \(network.description) for port 10081 …")

        await withTaskGroup(of: ProbeResult.self) { group in
            func probe(_ address: UInt32) {
                let host = ipv4String(address)
                group.addTask { await probeHost(host) }
            }

            var pending = hosts.makeIterator()
            for _ in 0..<64 {
                guard let address = pending.next() else { break }
                probe(address)
            }
            for await result in group {
                switch result {
                case .dtu(let host, let info):
                    found += 1
                    print("Found DTU \(info.dtuSerialNumber) at \(host)"
                          + "  (firmware \(info.dtu.softwareVersion), \(info.deviceCount) inverter(s))")
                    if !all {
                        group.cancelAll()
                        return
                    }
                case .silent(let host):
                    silent.append(host)
                case .closed:
                    break
                }
                if let address = pending.next() { probe(address) }
            }
        }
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
