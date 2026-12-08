import Testing
@testable import HAPKit

struct HTTPTests {
    @Test func parsesRequestWithBody() throws {
        var parser = HTTPRequestParser()
        let wire = "POST /pair-setup HTTP/1.1\r\nHost: Bridge._hap._tcp.local\r\nContent-Type: application/pairing+tlv8\r\nContent-Length: 6\r\n\r\n"
        let requests = try parser.feed(Array(wire.utf8) + [0x00, 0x01, 0x00, 0x06, 0x01, 0x01])
        #expect(requests == [HTTPRequest(
            method: "POST",
            path: "/pair-setup",
            headers: ["host": "Bridge._hap._tcp.local", "content-type": "application/pairing+tlv8", "content-length": "6"],
            body: [0x00, 0x01, 0x00, 0x06, 0x01, 0x01]
        )])
    }

    @Test func parsesQuery() throws {
        var parser = HTTPRequestParser()
        let requests = try parser.feed(Array("GET /characteristics?id=1.10%2C1.11&meta=1 HTTP/1.1\r\n\r\n".utf8))
        #expect(requests.first?.path == "/characteristics")
        #expect(requests.first?.query == ["id": "1.10,1.11", "meta": "1"])
        #expect(requests.first?.body == [])
    }

    @Test func buffersPartialRequests() throws {
        var parser = HTTPRequestParser()
        let wire = Array("PUT /characteristics HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}".utf8)
        var requests: [HTTPRequest] = []
        for byte in wire {
            requests += try parser.feed([byte])
        }
        #expect(requests.count == 1)
        #expect(requests.first?.body == Array("{}".utf8))
    }

    @Test func parsesPipelinedRequests() throws {
        var parser = HTTPRequestParser()
        let wire = "GET /accessories HTTP/1.1\r\n\r\nGET /characteristics?id=1.10 HTTP/1.1\r\n\r\n"
        let requests = try parser.feed(Array(wire.utf8))
        #expect(requests.map(\.path) == ["/accessories", "/characteristics"])
    }

    @Test func rejectsMalformedInput() {
        var parser = HTTPRequestParser()
        #expect(throws: HTTPParserError.malformedRequestLine) { try parser.feed(Array("HELLO\r\n\r\n".utf8)) }

        parser = HTTPRequestParser()
        #expect(throws: HTTPParserError.malformedHeader) { try parser.feed(Array("GET / HTTP/1.1\r\nNoColon\r\n\r\n".utf8)) }

        parser = HTTPRequestParser()
        #expect(throws: HTTPParserError.invalidContentLength) {
            try parser.feed(Array("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n".utf8))
        }

        parser = HTTPRequestParser()
        #expect(throws: HTTPParserError.headerTooLarge) {
            try parser.feed(Array(repeating: 0x41, count: HTTPRequestParser.maxHeaderLength + 1))
        }
    }

    @Test func serializesResponse() {
        let response = HTTPResponse(status: .ok, contentType: HTTPResponse.hapJSON, body: Array("{}".utf8))
        let expected = "HTTP/1.1 200 OK\r\nContent-Type: application/hap+json\r\nContent-Length: 2\r\n\r\n{}"
        #expect(response.serialized() == Array(expected.utf8))
    }

    @Test func serializesEmptyResponse() {
        let response = HTTPResponse(status: .noContent)
        #expect(response.serialized() == Array("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n".utf8))
    }
}
