import Foundation
import Testing
@testable import AppleNocaParserCore

@Test func fragmentedRequest() throws {
    let payload = Data(#"{"image":"dGVzdA==","model":"noca/parser"}"#.utf8)
    let header = "POST /v1/completions HTTP/1.1\r\nX-Model-Id: noca/parser\r\ncOnTeNt-LeNgTh: \(payload.count)\r\nExpect: 100-Continue\r\n\r\n"
    var parser = HTTPFramer()
    for byte in header.utf8.dropLast() {
        let waiting = try parser.receive(Data([byte]))
        #expect(waiting == nil)
        #expect(!parser.sendContinue)
    }
    let waiting = try parser.receive(Data([10]))
    #expect(waiting == nil)
    #expect(parser.sendContinue)
    let partial = try parser.receive(payload.prefix(5))
    #expect(partial == nil)
    #expect(!parser.sendContinue)
    let result = try parser.receive(payload.dropFirst(5))
    #expect(result?.route == .parse)
    #expect(result?.body == payload)
}

@Test func sizeLimitAndSplitBody() throws {
    var parser = HTTPFramer()
    var input = Data("POST /parse HTTP/1.1\r\nContent-Length: \(HTTPFramer.maxBody)\r\n\r\n".utf8)
    input.append(Data(repeating: 65, count: 1024))
    let partial = try parser.receive(input)
    #expect(partial == nil)
    let final = try parser.receive(Data(repeating: 66, count: HTTPFramer.maxBody - 1024))
    #expect(final?.body.count == HTTPFramer.maxBody)
    #expect(final?.body.first == 65 && final?.body.last == 66)
}

@Test(arguments: [
    ("POST /parse HTTP/1.1\r\nContent-Length: 26214401\r\nExpect: 100-continue", 413),
    ("POST /parse HTTP/1.1\r\nContent-Length: -1", 400),
    ("POST /parse HTTP/1.1\r\nContent-Length: 0\r\nContent-Length: 1", 400),
    ("POST /parse HTTP/1.1\r\nTransfer-Encoding: chunked", 400),
    ("POST /parse HTTP/1.1", 400), ("GET /parse HTTP/1.1", 405),
    ("POST /health HTTP/1.1", 405), ("GET /other HTTP/1.1", 404),
])
func badRequests(head: String, expected: Int) throws {
    var parser = HTTPFramer()
    do {
        _ = try parser.receive(Data((head + "\r\n\r\n").utf8))
        Issue.record("Unexpectedly accepted \(head)")
    } catch let error as HTTPError {
        #expect(error.status == expected)
        let response = HTTPResponse(error)
        #expect(String(decoding: response.wire, as: UTF8.self).hasPrefix("HTTP/1.1 \(expected) "))
        let json = try JSONDecoder().decode([String: String].self, from: response.body)
        #expect(json["error"] != nil)
    }
}

@Test func healthAndInvalidInput() async throws {
    let parser = VisionParser()
    for (input, expected) in [
        ("GET /health HTTP/1.1\r\n\r\n", 200),
        ("POST /parse HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}", 400),
        ("POST /v1/completions HTTP/1.1\r\nContent-Length: 13\r\n\r\n{\"image\":\"!\"}", 400),
    ] {
        var framer = HTTPFramer()
        let request = try #require(try framer.receive(Data(input.utf8)))
        let result = await HTTPResponse.handle(request, parser: parser)
        #expect(result.status == expected)
        let wire = String(decoding: result.wire, as: UTF8.self)
        #expect(wire.contains("Content-Length: \(result.body.count)\r\n"))
        #expect(wire.contains("Content-Type: application/json\r\n"))
    }
}

@Test func interimResponsePrecedesBodyRead() async throws {
    var reads = 0
    var writes: [Data] = []
    let interim = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
    try await HTTPServer.exchange(parser: VisionParser(), read: {
        reads += 1
        if reads == 1 {
            return (Data("POST /parse HTTP/1.1\r\nContent-Length: 2\r\nExpect: 100-continue\r\n\r\n".utf8), false)
        }
        #expect(writes == [interim])
        return (Data("{}".utf8), true)
    }, write: { writes.append($0) })
    #expect(writes.count == 2)
    #expect(writes.last?.starts(with: "HTTP/1.1 400".utf8) == true)
}

@Test func truncatedBody() async throws {
    var response = Data()
    try await HTTPServer.exchange(parser: VisionParser(), read: {
        (Data("POST /parse HTTP/1.1\r\nContent-Length: 50\r\n\r\n{}".utf8), true)
    }, write: { response = $0 })
    #expect(response.starts(with: "HTTP/1.1 400".utf8))
}
