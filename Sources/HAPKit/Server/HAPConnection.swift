import Foundation

/// What the server should do after feeding bytes into a `HAPConnection`.
public struct HAPConnectionOutput: Sendable, Equatable {
    /// Bytes to send, already encrypted if the connection is verified.
    public var bytes: [UInt8] = []
    /// Close the connection after sending `bytes`.
    public var close = false
    /// Set when Pair Setup finished; the caller should persist the pairings.
    public var newPairing: Pairing?
    /// Set when `/pairings` modified the pairings; the caller should persist them.
    public var pairingsChanged = false
    /// Controllers removed via `/pairings`; the server must close their other connections.
    public var removedPairings: [String] = []
    /// One line per handled request, e.g. `GET /accessories → 200`, for diagnostics.
    public var log: [String] = []
}

/// One HAP TCP connection, without any networking (the server feeds it raw TCP bytes).
///
/// Before Pair Verify only `/pair-setup` and `/pair-verify` are allowed; everything else gets
/// 470. The Pair Verify M4 response is still sent in plain text, all later traffic goes
/// through a `SecureChannel`.
public struct HAPConnection: Sendable {
    public let id: UUID
    private var parser = HTTPRequestParser()
    private var pairSetup: PairSetupSession?
    private var pairVerify: PairVerifySession?
    private var channel: SecureChannel?
    /// Controller that passed Pair Verify on this connection.
    public private(set) var controller: Pairing?
    /// Characteristics this connection wants EVENT notifications for (`"ev": true`).
    public private(set) var subscriptions: Set<HAPCharacteristicID> = []

    public init(id: UUID = UUID()) {
        self.id = id
    }

    public var isVerified: Bool { channel != nil }

    public mutating func receive(_ bytes: [UInt8], state: inout HAPAccessoryState) -> HAPConnectionOutput {
        var output = HAPConnectionOutput()
        let plaintext: [UInt8]
        do {
            plaintext = try channel?.decrypt(bytes) ?? bytes
        } catch {
            output.log.append("decryption failed: \(error)")
            output.close = true
            return output
        }

        let requests: [HTTPRequest]
        do {
            requests = try parser.feed(plaintext)
        } catch {
            output.log.append("malformed request: \(error)")
            output.bytes = send(HTTPResponse(status: .badRequest))
            output.close = true
            return output
        }

        for request in requests {
            // Keys must be switched after the response that completed Pair Verify, so handle one at a time.
            let (response, keys) = route(request, state: &state, output: &output)
            output.log.append(logLine(request, response))
            output.bytes += send(response)
            if let keys {
                channel = SecureChannel(accessory: keys)
            }
            if output.close { break }
        }
        return output
    }

    /// Encrypted EVENT message for the changes this connection subscribed to; empty if none apply.
    public mutating func event(_ changes: [HAPCharacteristicID: HAPValue]) -> [UInt8] {
        let relevant = changes.filter { subscriptions.contains($0.key) }
        guard isVerified, !relevant.isEmpty else { return [] }
        return send(HAPCharacteristicsEndpoint.event(relevant))
    }

    // MARK: - Routing

    private mutating func route(
        _ request: HTTPRequest, state: inout HAPAccessoryState, output: inout HAPConnectionOutput
    ) -> (HTTPResponse, SessionKeys?) {
        switch request.path {
        case "/pair-setup", "/pair-verify":
            guard request.method == "POST" else { return (HTTPResponse(status: .methodNotAllowed), nil) }
            guard let tlv = try? TLV8(decoding: request.body) else { return (HTTPResponse(status: .badRequest), nil) }
            if request.path == "/pair-setup" {
                return (tlvResponse(handlePairSetup(tlv, state: &state, output: &output)), nil)
            }
            let (reply, keys) = handlePairVerify(tlv, state: state)
            return (tlvResponse(reply), keys)
        default:
            guard isVerified else { return (HTTPResponse(status: .connectionAuthorizationRequired), nil) }
            return (routeVerified(request, state: &state, output: &output), nil)
        }
    }

    private mutating func routeVerified(
        _ request: HTTPRequest, state: inout HAPAccessoryState, output: inout HAPConnectionOutput
    ) -> HTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/accessories"):
            return HTTPResponse(status: .ok, contentType: HTTPResponse.hapJSON, body: state.database.json())
        case ("GET", "/characteristics"):
            return HAPCharacteristicsEndpoint.read(request, database: state.database, subscriptions: subscriptions)
        case ("PUT", "/characteristics"):
            return HAPCharacteristicsEndpoint.write(request, database: &state.database, subscriptions: &subscriptions)
        case ("POST", "/pairings"):
            return handlePairings(request, state: &state, output: &output)
        case (_, "/accessories"), (_, "/characteristics"), (_, "/pairings"):
            return HTTPResponse(status: .methodNotAllowed)
        default:
            return HTTPResponse(status: .notFound)
        }
    }

    private func handlePairings(
        _ request: HTTPRequest, state: inout HAPAccessoryState, output: inout HAPConnectionOutput
    ) -> HTTPResponse {
        guard let tlv = try? TLV8(decoding: request.body), let controller else {
            return HTTPResponse(status: .badRequest)
        }
        let result = HAPPairingsEndpoint.handle(tlv, controllerID: controller.identifier, pairings: &state.pairings)
        output.pairingsChanged = output.pairingsChanged || result.changed
        output.removedPairings += result.removed
        // A controller that removed itself loses this connection right after the response.
        if result.removed.contains(controller.identifier) { output.close = true }
        return tlvResponse(result.response)
    }

    private mutating func handlePairSetup(
        _ request: TLV8, state: inout HAPAccessoryState, output: inout HAPConnectionOutput
    ) -> TLV8 {
        if request.byte(.state) == 1 {
            if let error = state.beginPairSetup(on: id) { return error }
            pairSetup = PairSetupSession(setupCode: state.setupCode, identity: state.identity)
        }
        guard state.pairSetupOwner == id, var session = pairSetup else {
            return .pairingError(state: (request.byte(.state) ?? 0) &+ 1, .unknown)
        }

        let step = session.handle(request)
        pairSetup = step.isFinished ? nil : session
        if step.isFinished {
            state.finishPairSetup(step)
            output.newPairing = step.pairing
        }
        return step.response
    }

    private mutating func handlePairVerify(_ request: TLV8, state: HAPAccessoryState) -> (TLV8, SessionKeys?) {
        // A new M1 always starts over, e.g. after a failed attempt on the same connection.
        if request.byte(.state) == 1 {
            pairVerify = PairVerifySession(identity: state.identity)
        }
        guard !isVerified, var session = pairVerify else {
            return (.pairingError(state: (request.byte(.state) ?? 0) &+ 1, .unknown), nil)
        }

        let pairings = state.pairings
        let step = session.handle(request) { pairings[$0] }
        pairVerify = step.isFinished ? nil : session
        guard let verified = step.verified else { return (step.response, nil) }
        controller = verified.pairing
        return (step.response, verified.keys)
    }

    // MARK: - Helpers

    /// Includes the TLV state/error for pairing requests, since they all share one path.
    private func logLine(_ request: HTTPRequest, _ response: HTTPResponse) -> String {
        var line = "\(request.method) \(request.path)"
        if !request.query.isEmpty {
            line += "?" + request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        }
        if response.contentType == HTTPResponse.tlv8 {
            let requestTLV = try? TLV8(decoding: request.body)
            let responseTLV = try? TLV8(decoding: response.body)
            if let state = requestTLV?.byte(.state) { line += " M\(state)" }
            if let method = requestTLV?.byte(.method) { line += " method \(method)" }
            if let error = responseTLV?.byte(.error) { line += " error \(error)" }
        }
        if response.contentType == HTTPResponse.hapJSON || request.method == "PUT" {
            line += " " + (String(bytes: request.method == "PUT" ? request.body : response.body, encoding: .utf8) ?? "")
                .prefix(300)
        }
        return line + " → \(response.status.code)"
    }

    private func tlvResponse(_ tlv: TLV8) -> HTTPResponse {
        HTTPResponse(status: .ok, contentType: HTTPResponse.tlv8, body: tlv.encoded)
    }

    private mutating func send(_ response: HTTPResponse) -> [UInt8] {
        let bytes = response.serialized()
        return channel?.encrypt(bytes) ?? bytes
    }
}
