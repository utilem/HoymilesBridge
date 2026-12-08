import Foundation
import Network
import Observation
import os
import SolarStore

/// Finds SolarBar on the Mac via Bonjour and receives its live snapshots while the app is active.
@MainActor
@Observable
final class LiveClient {
    private static let log = Logger(subsystem: "local.hoymiles-bridge", category: "live")

    /// Last snapshot received; kept after disconnecting so the UI can fall back gracefully.
    private(set) var snapshot: LiveSnapshot?
    private(set) var isConnected = false
    /// Bonjour name of the Mac, e.g. "Mac mini".
    private(set) var serverName: String?
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task { await run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        isConnected = false
    }

    private func run() async {
        while !Task.isCancelled {
            do {
                let endpoint = try await NetworkBrowser(for: .bonjour(LiveSnapshot.serviceType)).run { endpoints in
                    if let first = endpoints.first { return .finish(first) }
                    return .continue
                }
                try await receive(from: endpoint)
            } catch {
                guard !Task.isCancelled else { break }
                Self.log.notice("Live connection ended: \(String(describing: error), privacy: .public)")
            }
            isConnected = false
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                break
            }
        }
        isConnected = false
    }

    /// Messages are length-prefixed JSON (see `LiveSnapshot.framed()`).
    private func receive(from endpoint: Bonjour.Endpoint) async throws {
        let connection = NetworkConnection(to: endpoint) { TCP() }
        while !Task.isCancelled {
            let header = try await connection.receive(exactly: LiveSnapshot.headerLength).content
            guard let length = LiveSnapshot.messageLength(header: header) else {
                throw LiveClientError.invalidHeader
            }
            let body = try await connection.receive(exactly: length).content
            snapshot = try LiveSnapshot.decode(body: body)
            serverName = endpoint.name
            isConnected = true
        }
    }
}

private enum LiveClientError: Error {
    case invalidHeader
}
