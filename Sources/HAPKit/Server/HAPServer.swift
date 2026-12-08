import Foundation
import Network

/// TCP server for HAP: accepts connections with `NWListener` and feeds their bytes into
/// `HAPConnection`s. All protocol logic lives in `HAPConnection`; this type only moves bytes.
public actor HAPServer {
    public private(set) var state: HAPAccessoryState
    private let port: NWEndpoint.Port
    private let queue = DispatchQueue(label: "HAPKit.HAPServer")
    private var listener: NWListener?
    private var connections: [UUID: (network: NWConnection, hap: HAPConnection)] = [:]
    private let advertisement: HAPAdvertisement
    /// TXT record currently registered with Bonjour; used to re-register only on changes.
    private var advertisedTXT: [String: String] = [:]
    /// Called whenever persistent state changed (e.g. a new pairing), typically `HAPStorage.save`.
    private let onStateChanged: @Sendable (HAPAccessoryState) -> Void
    /// Receives diagnostic lines (connections, requests, events).
    private let log: @Sendable (String) -> Void

    public init(
        state: HAPAccessoryState,
        advertisement: HAPAdvertisement,
        port: UInt16 = 51826,
        onStateChanged: @escaping @Sendable (HAPAccessoryState) -> Void = { _ in },
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.state = state
        self.advertisement = advertisement
        self.port = NWEndpoint.Port(rawValue: port) ?? 51826
        self.onStateChanged = onStateChanged
        self.log = log
    }

    public func start() throws {
        let listener = try NWListener(using: .tcp, on: port)
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        self.listener = listener
        updateAdvertisement()
        listener.start(queue: queue)
    }

    /// Registers (or re-registers) the `_hap._tcp` service if the TXT record changed,
    /// e.g. `sf` after the first pairing.
    private func updateAdvertisement() {
        let txt = advertisement.txtRecord(for: state)
        guard let listener, txt != advertisedTXT else { return }
        advertisedTXT = txt
        listener.service = NWListener.Service(
            name: advertisement.name,
            type: HAPAdvertisement.serviceType,
            txtRecord: NWTXTRecord(txt)
        )
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        advertisedTXT = [:]
        for id in Array(connections.keys) { close(id) }
    }

    /// Updates a characteristic from the accessory side (e.g. a new PV reading) and notifies
    /// every connection that subscribed to it. Unchanged values send nothing.
    public func setValue(_ value: HAPValue, for id: HAPCharacteristicID) {
        guard state.database.characteristic(id)?.value != value, state.database.setValue(value, for: id) else { return }
        for (connectionID, var entry) in connections {
            let bytes = entry.hap.event([id: value])
            connections[connectionID] = entry
            if !bytes.isEmpty {
                log("[\(connectionID.uuidString.prefix(4))] EVENT \(id.aid).\(id.iid) = \(value)")
                entry.network.send(content: Data(bytes), completion: .contentProcessed { _ in })
            }
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let hap = HAPConnection()
        connections[hap.id] = (connection, hap)
        log("[\(hap.id.uuidString.prefix(4))] connected from \(connection.endpoint)")
        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .failed, .cancelled:
                Task { await self?.close(hap.id) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNext(on: connection, id: hap.id)
    }

    /// Reads the next chunk; the following read is only scheduled after the chunk was handled,
    /// so bytes always reach the `HAPConnection` in order.
    private nonisolated func receiveNext(on connection: NWConnection, id: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            let bytes = data.map { Array($0) } ?? []
            Task { await self?.handle(bytes, id: id, isComplete: isComplete || error != nil) }
        }
    }

    private func handle(_ bytes: [UInt8], id: UUID, isComplete: Bool) {
        guard var entry = connections[id] else { return }
        let output = bytes.isEmpty ? HAPConnectionOutput() : entry.hap.receive(bytes, state: &state)
        connections[id] = entry
        for line in output.log { log("[\(id.uuidString.prefix(4))] \(line)") }

        if output.newPairing != nil || output.pairingsChanged {
            onStateChanged(state)
        }
        if !output.removedPairings.isEmpty {
            let removed = Set(output.removedPairings)
            for (otherID, other) in connections where otherID != id {
                if let controller = other.hap.controller?.identifier, removed.contains(controller) {
                    close(otherID)
                }
            }
        }
        updateAdvertisement()
        if !output.bytes.isEmpty {
            entry.network.send(content: Data(output.bytes), completion: .contentProcessed { _ in })
        }
        if output.close || isComplete {
            // Sends are queued in order, so the last response still goes out before the cancel.
            let network = entry.network
            network.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                network.cancel()
            })
            close(id, cancel: false)
        } else {
            receiveNext(on: entry.network, id: id)
        }
    }

    private func close(_ id: UUID, cancel: Bool = true) {
        guard let entry = connections.removeValue(forKey: id) else { return }
        log("[\(id.uuidString.prefix(4))] closed")
        state.connectionClosed(id)
        if cancel { entry.network.cancel() }
    }
}
