import Foundation
import Network
import os
import SolarStore

/// Advertises `_solarbar._tcp` via Bonjour and pushes every new `LiveSnapshot` (length-prefixed JSON)
/// to all connected iPhones; a new client gets the latest snapshot right away.
///
/// Uses the classic `NWListener` like `HAPServer`: with the newer `NetworkListener`, the Bonjour
/// registration failed with NoAuth (-65555) although the service type is declared in Info.plist.
/// All callbacks run on the main queue.
final class LiveServer {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var latestFrame: Data?
    private var restartTask: Task<Void, Never>?

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = NWListener.Service(
                name: Host.current().localizedName ?? "SolarBar", type: LiveSnapshot.serviceType
            )
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerChanged(state) }
            }
            listener.serviceRegistrationUpdateHandler = { change in
                Log.bridge.notice("Live server Bonjour \(String(describing: change), privacy: .public)")
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            Log.bridge.error("Live server failed to start: \(String(describing: error), privacy: .public)")
            scheduleRestart()
        }
    }

    func publish(_ snapshot: LiveSnapshot) {
        do {
            let frame = try snapshot.framed()
            latestFrame = frame
            for connection in connections.values { send(frame, on: connection) }
        } catch {
            Log.bridge.error("Encoding the live snapshot failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            Log.bridge.info("Live server ready on port \(self.listener?.port.map { "\($0)" } ?? "–", privacy: .public)")
        case .failed(let error):
            Log.bridge.error("Live server failed: \(String(describing: error), privacy: .public)")
            listener?.cancel()
            listener = nil
            scheduleRestart()
        default:
            break
        }
    }

    /// Retries after failures, e.g. while the network is down.
    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            start()
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled:
                    self?.connections[id] = nil
                    Log.bridge.notice("Live client disconnected (\(self?.connections.count ?? 0) left)")
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
        watchForClose(connection)
        if let latestFrame { send(latestFrame, on: connection) }
        Log.bridge.notice("Live client connected (\(self.connections.count) total)")
    }

    private func send(_ frame: Data, on connection: NWConnection) {
        connection.send(content: frame, completion: .contentProcessed { error in
            if error != nil { connection.cancel() }
        })
    }

    /// Clients never send anything; a completed or failed receive means they went away.
    private func watchForClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] _, _, isComplete, error in
            MainActor.assumeIsolated {
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self?.watchForClose(connection)
                }
            }
        }
    }
}
