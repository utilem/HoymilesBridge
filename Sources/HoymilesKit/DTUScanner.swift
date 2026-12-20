import Foundation

/// Finds DTUs in local IPv4 networks. The DTU offers no Bonjour service, so
/// every address is asked for its device information on port 10081; only DTUs
/// answer with a valid frame.
public enum DTUScanner {
    /// An IPv4 network to scan, host byte order.
    public struct Network: Hashable, Sendable, CustomStringConvertible {
        public var interface: String
        public var address: UInt32
        public var mask: UInt32

        public var prefixLength: Int { mask.nonzeroBitCount }

        /// All host addresses except network and broadcast address.
        public var hosts: [UInt32] {
            let broadcast = address | ~mask
            guard broadcast > address + 1 else { return [] }
            return Array(address + 1..<broadcast)
        }

        public var description: String {
            "\(interface) (\(DTUScanner.string(fromIPv4: address))/\(prefixLength))"
        }

        /// Parses "192.168.178" or "192.168.178.0" as a /24 network.
        public init?(prefix: String) {
            let parts = prefix.split(separator: ".").map { UInt32($0) }
            guard (3...4).contains(parts.count), parts.allSatisfy({ ($0 ?? 256) < 256 }) else { return nil }
            let octets = parts.compactMap { $0 }
            self.init(interface: "given", address: octets[0] << 24 | octets[1] << 16 | octets[2] << 8, mask: 0xFFFF_FF00)
        }

        init(interface: String, address: UInt32, mask: UInt32) {
            self.interface = interface
            self.address = address & mask
            self.mask = mask
        }
    }

    public struct Hit: Sendable {
        public var host: String
        public var information: DeviceInformation
    }

    public struct Result: Sendable {
        public var found: [Hit] = []
        /// Hosts with port 10081 open that did not answer (e.g. a DTU busy with SolarBar).
        public var silent: [String] = []
    }

    public static func string(fromIPv4 address: UInt32) -> String {
        [24, 16, 8, 0].map { String((address >> $0) & 0xFF) }.joined(separator: ".")
    }

    /// IPv4 networks of the active Ethernet/Wi-Fi interfaces (`en*`), without
    /// link-local ones. Networks larger than /22 are narrowed to the /24 around
    /// the own address.
    public static func localNetworks() -> [Network] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var result: [Network] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), flags & IFF_UP != 0,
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

            let network = Network(interface: name, address: own, mask: mask)
            if !result.contains(where: { $0.address == network.address && $0.mask == network.mask }) {
                result.append(network)
            }
        }
        return result
    }

    /// Scans one network, 64 addresses at a time. With `stopAtFirst` the
    /// remaining probes are cancelled as soon as a DTU answered.
    public static func scan(_ network: Network, stopAtFirst: Bool = true) async -> Result {
        var result = Result()
        await withTaskGroup(of: Probe.self) { group in
            var pending = network.hosts.makeIterator()
            func addNext() {
                guard let address = pending.next() else { return }
                let host = string(fromIPv4: address)
                group.addTask { await probe(host) }
            }

            for _ in 0..<64 { addNext() }
            for await outcome in group {
                switch outcome {
                case .dtu(let hit):
                    result.found.append(hit)
                    if stopAtFirst {
                        group.cancelAll()
                        return
                    }
                case .silent(let host):
                    result.silent.append(host)
                case .closed:
                    break
                }
                addNext()
            }
        }
        return result
    }

    private enum Probe: Sendable {
        case closed
        case silent(String)
        case dtu(Hit)
    }

    /// Two stages: a short connection test filters out the many unused addresses,
    /// then only open ports get the device information request with a generous
    /// timeout and one retry (the DTU's Wi-Fi is slow, and it may be busy with SolarBar).
    private static func probe(_ host: String) async -> Probe {
        let client = DTUClient(host: host, timeout: .seconds(5))
        guard await client.acceptsConnections(timeout: .milliseconds(1500)) else { return .closed }
        // Give the DTU a moment to release the test connection; it serves one at a time.
        try? await Task.sleep(for: .milliseconds(500))
        for _ in 0..<2 where !Task.isCancelled {
            if let info = try? await client.information() {
                return .dtu(Hit(host: host, information: info))
            }
        }
        return .silent(host)
    }
}
