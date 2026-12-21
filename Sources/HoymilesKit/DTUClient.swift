import Foundation
import Network

public enum DTUError: Error, Sendable {
    case timeout
    case cancelled
    case connection(String)
    case connectionClosed(receivedBytes: Int)
    case frame(FrameError)
    case decoding(String)
    case rejected(errorCode: Int32)
    /// A WPA passphrase must have 8–63 bytes; anything else could lock the access point.
    case invalidAccessPointPassword
}

/// Talks to a Hoymiles DTU (here: the WiFi stick built into an HMS-xxxW-2T)
/// on TCP port 10081. Like the official app, every request uses its own
/// short-lived TCP connection.
///
/// Note: the firmware dislikes frequent polling. Keep at least ~30 s between
/// `realData()` calls in a long-running service.
public actor DTUClient {
    public let host: String
    public let port: UInt16
    public let timeout: Duration

    /// Minimum spacing between two requests (same as hoymiles-wifi).
    private let minimumSpacing: Duration = .seconds(2)
    private var lastRequest: ContinuousClock.Instant?
    private var sequence: UInt16 = 0

    public init(host: String, port: UInt16 = 10081, timeout: Duration = .seconds(10)) {
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    /// Live values: total power, per-inverter AC data and per-panel DC data.
    public func realData() async throws -> RealDataNew {
        var result = try await realDataPage(0)
        if result.pageCount > 1 {
            for page in 1..<result.pageCount {
                result.merge(try await realDataPage(page))
            }
        }
        return result
    }

    private func realDataPage(_ page: Int32) async throws -> RealDataNew {
        let request = RealDataNewRequest(date: Date(), page: page)
        let payload = try await send(.realDataNew, payload: request.serialized())
        do {
            return try RealDataNew(protobuf: payload)
        } catch {
            throw DTUError.decoding(String(describing: error))
        }
    }

    /// Today's power curve (one sample per `stepTime`, usually 60 s).
    /// `requestedDay` is passed through as-is; its meaning for values > 0 is
    /// not yet verified on the device.
    public func histPower(requestedDay: UInt32 = 0) async throws -> HistPower {
        var result = try await histPowerPage(0, requestedDay: requestedDay)
        if result.pageCount > 1 {
            for page in 1..<result.pageCount {
                result.merge(try await histPowerPage(page, requestedDay: requestedDay))
            }
        }
        return result
    }

    /// A single, unmerged page of `histPower(requestedDay:)` (for diagnostics).
    public func histPowerPage(_ page: Int32, requestedDay: UInt32) async throws -> HistPower {
        let request = HistPowerRequest(date: Date(), page: page, requestedDay: requestedDay)
        let payload = try await send(.appGetHistPower, payload: request.serialized())
        do {
            return try HistPower(protobuf: payload)
        } catch {
            throw DTUError.decoding(String(describing: error))
        }
    }

    /// Serial numbers and firmware versions of the DTU and its inverters.
    public func information() async throws -> DeviceInformation {
        let payload = try await send(.appInformationData, payload: InformationRequest(date: Date()).serialized())
        do {
            return try DeviceInformation(protobuf: payload)
        } catch {
            throw DTUError.decoding(String(describing: error))
        }
    }

    /// Network and server settings of the DTU.
    public func configuration() async throws -> DTUConfiguration {
        let payload = try await send(.getConfig, payload: ConfigRequest(date: Date()).serialized())
        do {
            return try DTUConfiguration(protobuf: payload)
        } catch {
            throw DTUError.decoding(String(describing: error))
        }
    }

    /// Makes the DTU join the given Wi-Fi network (usually sent while connected
    /// to the DTU's own access point). `accessPointPassword` must be the one that
    /// currently works (e.g. from the device label); it is written so the access
    /// point stays reachable. All other settings are written back unchanged.
    public func setWiFi(ssid: String, password: String, accessPointPassword: String) async throws {
        guard (8...63).contains(accessPointPassword.utf8.count) else {
            throw DTUError.invalidAccessPointPassword
        }
        let current = try await configuration()
        let request = SetConfigRequest(
            configuration: current.joiningWiFi(ssid: ssid, password: password, accessPointPassword: accessPointPassword),
            date: Date()
        )
        let payload = try await send(.setConfig, payload: request.serialized())
        let result: SetConfigResult
        do {
            result = try SetConfigResult(protobuf: payload)
        } catch {
            throw DTUError.decoding(String(describing: error))
        }
        if result.errorCode != 0 {
            throw DTUError.rejected(errorCode: result.errorCode)
        }
    }

    /// Whether the host accepts TCP connections on the DTU port; sends no request.
    public func acceptsConnections(timeout: Duration) async -> Bool {
        (try? await TCPExchange.run(nil, host: host, port: port, timeout: timeout)) != nil
    }

    // MARK: - Transport

    private func send(_ command: Command, payload: Data) async throws -> [UInt8] {
        if let last = lastRequest {
            let elapsed = ContinuousClock.now - last
            if elapsed < minimumSpacing {
                try await Task.sleep(for: minimumSpacing - elapsed)
            }
        }

        sequence &+= 1
        let frame = Frame.encode(command: command.rawValue, sequence: sequence, payload: payload)
        defer { lastRequest = .now }

        let response = try await TCPExchange.run(frame, host: host, port: port, timeout: timeout)
        do {
            return try Frame.decode(response).payload
        } catch let error as FrameError {
            throw DTUError.frame(error)
        }
    }
}

/// One request/response round trip over a fresh NWConnection, or only the
/// connection setup when `request` is nil. All mutable state is confined to `queue`.
private final class TCPExchange: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "HoymilesKit.TCPExchange")
    private let request: Data?
    private var buffer: [UInt8] = []
    private var continuation: CheckedContinuation<[UInt8], Error>?

    private init(request: Data?, host: String, port: UInt16) {
        self.request = request
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!,
            using: .tcp
        )
    }

    static func run(_ request: Data?, host: String, port: UInt16, timeout: Duration) async throws -> [UInt8] {
        // onCancel of an already cancelled task runs before start() stores the
        // continuation, so it could not end the exchange early.
        guard !Task.isCancelled else { throw DTUError.cancelled }
        let exchange = TCPExchange(request: request, host: host, port: port)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                exchange.start(continuation, timeout: timeout)
            }
        } onCancel: {
            exchange.queue.async { exchange.finish(.failure(DTUError.cancelled)) }
        }
    }

    private func start(_ continuation: CheckedContinuation<[UInt8], Error>, timeout: Duration) {
        queue.async { [self] in
            self.continuation = continuation

            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    if request == nil {
                        finish(.success([]))
                    } else {
                        sendRequest()
                    }
                case .waiting(let error), .failed(let error):
                    // .waiting = not reachable right now (e.g. inverter off at night)
                    finish(.failure(DTUError.connection(error.localizedDescription)))
                default:
                    break
                }
            }
            connection.start(queue: queue)

            let (seconds, attoseconds) = timeout.components
            let interval = Double(seconds) + Double(attoseconds) / 1e18
            queue.asyncAfter(deadline: .now() + interval) { [self] in
                finish(.failure(DTUError.timeout))
            }
        }
    }

    private func sendRequest() {
        connection.send(content: request, completion: .contentProcessed { [self] error in
            if let error {
                finish(.failure(DTUError.connection(error.localizedDescription)))
            } else {
                receive()
            }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, isComplete, error in
            if let data { buffer.append(contentsOf: data) }

            // The header tells us how many bytes the whole frame has.
            if let expected = Frame.announcedLength(buffer), buffer.count >= expected {
                finish(.success(Array(buffer.prefix(expected))))
            } else if let error {
                finish(.failure(DTUError.connection(error.localizedDescription)))
            } else if isComplete {
                finish(.failure(DTUError.connectionClosed(receivedBytes: buffer.count)))
            } else {
                receive()
            }
        }
    }

    /// Resumes the continuation exactly once and tears down the connection.
    private func finish(_ result: Result<[UInt8], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}
