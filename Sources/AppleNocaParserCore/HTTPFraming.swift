import Foundation

struct HTTPError: Error, Equatable {
    let status: Int
    let message: String
    var allow: String?

    static let badRequest = HTTPError(status: 400, message: "Malformed HTTP request")
    static let forbidden = HTTPError(status: 403, message: "Forbidden")
    static let unauthorized = HTTPError(status: 401, message: "Unauthorized")
    static let busy = HTTPError(status: 503, message: "Service unavailable")
    static let tooLarge = HTTPError(status: 413, message: "Request body exceeds 25 MiB")
}

struct HTTPRequest: Sendable {
    enum Route: Sendable { case health, parse }
    let route: Route
    let body: Data
}

/// One request per connection. Never scan the image body for header delimiters.
struct HTTPFramer {
    static let maxBody = 25 * 1024 * 1024
    static let maxHeader = 32 * 1024
    private static let delimiter = Data("\r\n\r\n".utf8)

    private let allowedLoopbackOnly: Bool
    private let expectedBearerToken: String?
    private let boundHost: String?

    init(allowedLoopbackOnly: Bool = false, expectedBearerToken: String? = nil, boundHost: String? = nil) {
        self.allowedLoopbackOnly = allowedLoopbackOnly
        self.expectedBearerToken = expectedBearerToken
        self.boundHost = boundHost
    }

    private var header = Data()
    private var body = Data()
    private var route: HTTPRequest.Route?
    private var length = 0
    private(set) var sendContinue = false

    mutating func receive(_ chunk: Data) throws -> HTTPRequest? {
        sendContinue = false
        if route == nil {
            let offset = max(0, header.count - 3)
            header.append(chunk)
            guard let end = header.range(of: Self.delimiter, in: offset..<header.endIndex) else {
                guard header.count <= Self.maxHeader else { throw HTTPError.badRequest }
                return nil
            }
            guard end.upperBound <= Self.maxHeader,
                  let head = String(data: header[..<end.lowerBound], encoding: .utf8)
            else { throw HTTPError.badRequest }
            try parseHead(head)
            body.append(header[end.upperBound...].prefix(length))
            header = Data()
        } else {
            body.append(chunk.prefix(length - body.count))
        }
        guard let route, body.count == length else { return nil }
        return HTTPRequest(route: route, body: body)
    }

    private static func isTokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: true
        default: "!#$%&'*+-.^_`|~".utf8.contains(byte)
        }
    }

    // Match the entire authority, never a DNS suffix, userinfo or a URL path.
    private func isLocalAuthority(_ authority: String) -> Bool {
        var host = authority[...]
        if !host.hasSuffix("]"), let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard port.utf8.allSatisfy({ (48...57).contains($0) }), UInt16(port) != nil else { return false }
            host = host[..<colon]
        }
        switch host.lowercased() {
        case "localhost", "127.0.0.1", "[::1]": return true
        default:
            guard let boundHost else { return false }
            return host == (boundHost.contains(":") ? "[\(boundHost)]" : boundHost)
        }
    }

    private func isLocalOrigin(_ value: String) -> Bool {
        guard let separator = value.range(of: "://"),
              !value[..<separator.lowerBound].isEmpty,
              value[..<separator.lowerBound].utf8.allSatisfy(Self.isTokenByte) else { return false }
        return isLocalAuthority(String(value[separator.upperBound...]))
    }

    private static func matchesBearer(_ authorization: String, token: String) -> Bool {
        let received = Array(authorization.utf8)
        let expected = Array(("Bearer " + token).utf8)
        // Compare every expected byte, including after a mismatch or short input.
        var difference = received.count ^ expected.count
        for i in expected.indices {
            let byte: UInt8 = i < received.count ? received[i] : 0
            difference |= Int(byte ^ expected[i])
        }
        return difference == 0
    }

    private mutating func parseHead(_ head: String) throws {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[1].hasPrefix("/"),
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { throw HTTPError.badRequest }
        var hasHost = false
        var authorization: String?
        var hasLength = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy(Self.isTokenByte) else { throw HTTPError.badRequest }
            let key = line[..<colon].lowercased()
            let raw = line[line.index(after: colon)...]
            guard raw.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else { throw HTTPError.badRequest }
            let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            switch key {
            case "host":
                guard !hasHost else { throw HTTPError.badRequest }
                hasHost = true
                if allowedLoopbackOnly && !isLocalAuthority(value) { throw HTTPError.forbidden }
            case "origin":
                guard isLocalOrigin(value) else { throw HTTPError.forbidden }
            case "sec-fetch-site":
                if value.lowercased() == "cross-site" { throw HTTPError.forbidden }
            case "authorization":
                guard authorization == nil else { throw HTTPError.badRequest }
                authorization = value
            case "content-length":
                guard !hasLength, !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) })
                else { throw HTTPError.badRequest }
                guard let count = Int(value), count <= Self.maxBody else { throw HTTPError.tooLarge }
                length = count
                hasLength = true
            case "transfer-encoding":
                throw HTTPError(status: 400, message: "Use Content-Length instead of Transfer-Encoding")
            case "expect":
                guard value.lowercased() == "100-continue" else { throw HTTPError.badRequest }
                sendContinue = true
            default: break
            }
        }
        let path = parts[1].prefix { $0 != "?" }
        let method: String
        switch path {
        case "/health":
            route = .health
            method = "GET"
        case "/parse", "/v1/completions":
            route = .parse
            method = "POST"
        default: throw HTTPError(status: 404, message: "Route not found")
        }
        guard parts[0] == method else {
            throw HTTPError(status: 405, message: "Method not allowed", allow: method)
        }

        if route == .parse, let token = expectedBearerToken, !token.isEmpty {
            guard let authorization, Self.matchesBearer(authorization, token: token) else {
                throw HTTPError.unauthorized
            }
        }
        if method == "POST" && !hasLength {
            throw HTTPError(status: 400, message: "Content-Length required")
        }
    }
}

struct HTTPResponse: Sendable {
    let status: Int
    let body: Data
    var allow: String?

    init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    init(_ error: HTTPError) {
        status = error.status
        allow = error.allow
        body = (try? JSONEncoder().encode(["error": error.message])) ?? Data("{}".utf8)
    }

    var wire: Data {
        let reason = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        case 503: "Service Unavailable"
        default: "Internal Server Error"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
        if status == 401 { head += "WWW-Authenticate: Bearer\r\n" }
        if status == 503 { head += "Retry-After: 1\r\n" }
        if let allow { head += "Allow: \(allow)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    static func handle(_ request: HTTPRequest, parser: VisionParser,
                       limiter: ParseLimiter = ParseLimiter()) async -> HTTPResponse {
        await handle(request) { try await limiter.parse($0, using: parser) }
    }

    static func handle(_ request: HTTPRequest, parse: (Data) async throws -> Data) async -> HTTPResponse {
        switch request.route {
        case .health:
            return HTTPResponse(status: 200, body: Data(#"{"status":"ok","engine":"apple-vision-ane"}"#.utf8))
        case .parse:
            do {
                return HTTPResponse(status: 200, body: try await parse(request.body))
            } catch let error as HTTPError {
                return HTTPResponse(error)
            } catch is DecodingError {
                return HTTPResponse(HTTPError(status: 400, message: "Expected JSON with image and optional include_som"))
            } catch ParserError.invalidImage {
                return HTTPResponse(HTTPError(status: 400, message: "Expected a base64 PNG or JPEG"))
            } catch ParserError.imageTooLarge {
                return HTTPResponse(HTTPError(status: 413, message: "Image exceeds 64 megapixels"))
            } catch {
                return HTTPResponse(HTTPError(status: 500, message: "Image processing failed"))
            }
        }
    }
}
