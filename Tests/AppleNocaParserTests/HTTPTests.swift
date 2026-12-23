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

private func exchangeWire(_ input: String, framer: HTTPFramer = HTTPFramer(),
                          limiter: ParseLimiter = ParseLimiter()) async throws -> String {
    var wire = Data()
    try await HTTPServer.exchange(parser: VisionParser(), framer: framer, limiter: limiter, read: {
        (Data(input.utf8), true)
    }, write: { wire.append($0) })
    return String(decoding: wire, as: UTF8.self)
}

@Test(arguments: [
    "Origin: https://example.org", "Origin: null", "Origin: http://localhost.example.org:8095",
    "Origin: https://localhost@external.example", "Origin: http://[::1].example.org",
    "Sec-Fetch-Site: cross-site", "SeC-FeTcH-SiTe: CROSS-SITE",
])
func browserChecks(header: String) async throws {
    let request = "POST /parse HTTP/1.1\r\nExpect: 100-continue\r\n\(header)\r\nContent-Length: 15\r\n\r\n"
    let wire = try await exchangeWire(request)
    #expect(wire.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
    #expect(!wire.contains("100 Continue"))
}

@Test(arguments: [
    "evil.example:8095", "localhost.attacker.test", "localhost@evil.test", "127.0.0.1:80:80",
    "[::1]:bogus", "127.0.0.1./", "::1", "", "localhost:65536", "localhost:+1",
])
func rebindingProtection(host: String) async throws {
    let input = "GET /health HTTP/1.1\r\nHost: \(host)\r\n\r\n"
    let wire = try await exchangeWire(input, framer: HTTPFramer(allowedLoopbackOnly: true))
    #expect(wire.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
}

@Test(arguments: [
    "Host : localhost", "Bad(Name): value", "Bad/Name: value", "X: abc\0def", "X: \u{7f}",
    "X: \u{1f}", "Host: localhost\r\nhOSt: 127.0.0.1", "X: foo\nOrigin: null",
])
func malformedHeaders(header: String) async throws {
    let wire = try await exchangeWire("GET /health HTTP/1.1\r\n\(header)\r\n\r\n")
    #expect(wire.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
}

@Test func loopbackAndOpenHealth() async throws {
    let framer = HTTPFramer(allowedLoopbackOnly: true, expectedBearerToken: "secret", boundHost: "127.0.0.2")
    for host in ["LoCaLhOsT", "localhost:8095", "127.0.0.1", "[::1]", "[::1]:8095", "127.0.0.2:80"] {
        let input = "GET /health HTTP/1.1\r\nHost:\t\(host)\r\nOrigin: http://\(host)\r\nX-Test: a\tb\r\n\r\n"
        #expect(try await exchangeWire(input, framer: framer).hasPrefix("HTTP/1.1 200 OK"))
    }
    #expect(try await exchangeWire("GET /health HTTP/1.0\r\n\r\n", framer: framer).hasPrefix("HTTP/1.1 200 OK"))
    #expect(try await exchangeWire("GET /health HTTP/1.1\r\nHost: server.local\r\n\r\n").hasPrefix("HTTP/1.1 200 OK"))
}

@Test(arguments: ["/parse", "/v1/completions"])
func optionalBearerAuth(route: String) async throws {
    let image = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    let payload = #"{"image":"\#(image.base64EncodedString())","include_som":false}"#
    let head = "POST \(route)?model=noca HTTP/1.1\r\nContent-Length: \(payload.utf8.count)\r\n"
    let secured = HTTPFramer(allowedLoopbackOnly: true, expectedBearerToken: "secret")
    for auth in ["", "Authorization: Bearer secreT\r\n", "Authorization: Bearer secret2\r\n", "Authorization: Basic secret\r\n"] {
        let wire = try await exchangeWire(head + auth + "Expect: 100-continue\r\n\r\n", framer: secured)
        #expect(wire.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        #expect(wire.contains("WWW-Authenticate: Bearer\r\n"))
    }
    for (framer, auth) in [(secured, "Authorization: Bearer secret\r\n"),
                           (HTTPFramer(allowedLoopbackOnly: true), ""), (HTTPFramer(expectedBearerToken: ""), "")] {
        var parser = framer
        let request = try #require(try parser.receive(Data((head + auth + "\r\n" + payload).utf8)))
        #expect(request.route == .parse)
        let response = await HTTPResponse.handle(request) { body in
            try await VisionParser().parse(body: body, detect: fixtureDetector)
        }
        #expect(response.status == 200)
    }
}

@Test func boundedParseQueueAndCancellation() async throws {
    let limiter = ParseLimiter()
    try #require(await limiter.acquire())
    try #require(await limiter.acquire())
    let waiting = (0..<4).map { _ in
        Task {
            guard await limiter.acquire() else { return false }
            await limiter.release()
            return true
        }
    }
    defer { for task in waiting { task.cancel() } }
    let deadline = ContinuousClock.now + .seconds(3)
    while await limiter.queued < 4 && ContinuousClock.now < deadline { await Task.yield() }
    try #require(await limiter.queued == 4)
    let busy = try await exchangeWire("POST /parse HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}", limiter: limiter)
    #expect(busy.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"))
    #expect(busy.contains("Retry-After: 1\r\n"))
    let health = try await exchangeWire("GET /health HTTP/1.1\r\n\r\n", limiter: limiter)
    #expect(health.hasPrefix("HTTP/1.1 200 OK"))
    waiting[0].cancel()
    #expect(await waiting[0].value == false)
    #expect(await limiter.queued == 3)
    // Returning one permit should let all three remaining waiters run in turn.
    await limiter.release()
    for task in waiting.dropFirst() { #expect(await task.value) }
    #expect(await limiter.queued == 0)
    await limiter.release()
}
