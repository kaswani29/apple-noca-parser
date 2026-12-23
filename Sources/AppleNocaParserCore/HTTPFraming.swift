import Foundation

struct HTTPError: Error, Equatable {
    let status: Int
    let message: String
    var allow: String?

    static let badRequest = HTTPError(status: 400, message: "Malformed HTTP request")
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

    private mutating func parseHead(_ head: String) throws {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[1].hasPrefix("/"),
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { throw HTTPError.badRequest }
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

        var hasLength = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy({ $0 > 32 && $0 < 127 }),
                  !line.contains("\n"), !line.contains("\r") else { throw HTTPError.badRequest }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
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
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        default: "Internal Server Error"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
        if let allow { head += "Allow: \(allow)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    static func handle(_ request: HTTPRequest, parser: VisionParser) async -> HTTPResponse {
        switch request.route {
        case .health:
            return HTTPResponse(status: 200, body: Data(#"{"status":"ok","engine":"apple-vision-ane"}"#.utf8))
        case .parse:
            do {
                return HTTPResponse(status: 200, body: try await parser.parse(body: request.body))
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
