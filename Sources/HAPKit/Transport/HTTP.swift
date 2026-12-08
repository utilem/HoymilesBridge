import Foundation

/// Errors while parsing an HTTP request. The caller should answer 400 (if possible) and close the connection.
public enum HTTPParserError: Error, Equatable {
    case malformedRequestLine
    case malformedHeader
    case invalidContentLength
    case headerTooLarge
    case bodyTooLarge
}

/// A parsed HTTP/1.1 request as sent by a HomeKit controller.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    /// Path without query, e.g. `/characteristics`.
    public var path: String
    /// Decoded query parameters, e.g. `["id": "1.10,1.11"]`.
    public var query: [String: String]
    /// Header fields with lowercased names.
    public var headers: [String: String]
    public var body: [UInt8]

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: [UInt8] = []) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

/// Incremental HTTP/1.1 request parser. Like `SecureChannel` it is pure: the server feeds it
/// (decrypted) TCP bytes and gets back every request completed so far. Only `Content-Length`
/// bodies are supported – HomeKit controllers never use chunked requests.
public struct HTTPRequestParser: Sendable {
    public static let maxHeaderLength = 8 * 1024
    public static let maxBodyLength = 64 * 1024

    private static let headerTerminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) throws(HTTPParserError) -> [HTTPRequest] {
        buffer += bytes
        var requests: [HTTPRequest] = []
        while let headerEnd = Self.find(Self.headerTerminator, in: buffer) {
            guard headerEnd <= Self.maxHeaderLength else { throw .headerTooLarge }
            var request = try Self.parseHead(buffer[0..<headerEnd])

            var bodyLength = 0
            if let value = request.headers["content-length"] {
                guard let length = Int(value.trimmingCharacters(in: .whitespaces)), length >= 0 else {
                    throw .invalidContentLength
                }
                bodyLength = length
            }
            guard bodyLength <= Self.maxBodyLength else { throw .bodyTooLarge }

            let bodyStart = headerEnd + Self.headerTerminator.count
            guard buffer.count >= bodyStart + bodyLength else { break }
            request.body = Array(buffer[bodyStart..<(bodyStart + bodyLength)])
            buffer.removeFirst(bodyStart + bodyLength)
            requests.append(request)
        }
        if requests.isEmpty, buffer.count > Self.maxHeaderLength, Self.find(Self.headerTerminator, in: buffer) == nil {
            throw .headerTooLarge
        }
        return requests
    }

    // MARK: - Helpers

    private static func parseHead(_ bytes: ArraySlice<UInt8>) throws(HTTPParserError) -> HTTPRequest {
        guard let text = String(bytes: bytes, encoding: .utf8) else { throw .malformedRequestLine }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), requestLine[1].hasPrefix("/") else {
            throw .malformedRequestLine
        }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw .malformedHeader }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { throw .malformedHeader }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        let target = requestLine[1]
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        return HTTPRequest(
            method: String(requestLine[0]),
            path: String(parts[0]),
            query: parts.count > 1 ? parseQuery(parts[1]) : [:],
            headers: headers
        )
    }

    private static func parseQuery(_ query: Substring) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let keyValue = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(keyValue[0]).removingPercentEncoding ?? String(keyValue[0])
            let value = keyValue.count > 1 ? String(keyValue[1]) : ""
            result[key] = value.removingPercentEncoding ?? value
        }
        return result
    }

    private static func find(_ pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        for start in 0...(bytes.count - pattern.count) where bytes[start..<(start + pattern.count)].elementsEqual(pattern) {
            return start
        }
        return nil
    }
}

/// HTTP status codes used by HAP.
public struct HTTPStatus: Sendable, Equatable {
    public let code: Int
    public let reason: String

    public static let ok = HTTPStatus(code: 200, reason: "OK")
    public static let noContent = HTTPStatus(code: 204, reason: "No Content")
    public static let multiStatus = HTTPStatus(code: 207, reason: "Multi-Status")
    public static let badRequest = HTTPStatus(code: 400, reason: "Bad Request")
    public static let notFound = HTTPStatus(code: 404, reason: "Not Found")
    public static let methodNotAllowed = HTTPStatus(code: 405, reason: "Method Not Allowed")
    public static let unprocessableEntity = HTTPStatus(code: 422, reason: "Unprocessable Entity")
    /// HAP-specific: the request needs an encrypted (pair-verified) connection.
    public static let connectionAuthorizationRequired = HTTPStatus(code: 470, reason: "Connection Authorization Required")
    public static let internalServerError = HTTPStatus(code: 500, reason: "Internal Server Error")
    public static let serviceUnavailable = HTTPStatus(code: 503, reason: "Service Unavailable")
}

/// An HTTP response; `serialized()` produces the bytes to send (or to encrypt first).
public struct HTTPResponse: Sendable, Equatable {
    public static let tlv8 = "application/pairing+tlv8"
    public static let hapJSON = "application/hap+json"

    public var status: HTTPStatus
    public var contentType: String?
    public var body: [UInt8]
    /// HAP notifications use `EVENT/1.0` instead of `HTTP/1.1` in the status line.
    public var isEvent: Bool

    public init(status: HTTPStatus, contentType: String? = nil, body: [UInt8] = [], isEvent: Bool = false) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.isEvent = isEvent
    }

    public func serialized() -> [UInt8] {
        var head = "\(isEvent ? "EVENT/1.0" : "HTTP/1.1") \(status.code) \(status.reason)\r\n"
        if let contentType {
            head += "Content-Type: \(contentType)\r\n"
        }
        head += "Content-Length: \(body.count)\r\n\r\n"
        return Array(head.utf8) + body
    }
}
