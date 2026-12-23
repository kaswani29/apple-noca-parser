import Foundation
import Network

/// Keep at most two images decoded at once. Queued requests retain only their
/// encoded bodies, and cancelled waiters give up their place immediately.
actor ParseLimiter {
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    var queued: Int { waiters.count }

    func parse(_ body: Data, using parser: VisionParser) async throws -> Data {
        guard await acquire() else { throw HTTPError.busy }
        defer { release() }
        try Task.checkCancellation()
        return try await parser.parse(body: body)
    }

    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < 2 {
            active += 1
            return true
        }
        guard waiters.count < 4 else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append((id, $0)) }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    func release() {
        if waiters.isEmpty { active -= 1 }
        else { waiters.removeFirst().continuation.resume(returning: true) }
    }
}

/// The main actor owns the listener and connection registry. Each HTTP exchange
/// runs independently off the main actor, including Vision and image encoding.
@MainActor
public final class HTTPServer {
    private let listener: NWListener
    private let parser: VisionParser
    private let limiter = ParseLimiter()
    private let framer: HTTPFramer
    public let isLoopback: Bool
    private var clients: [ObjectIdentifier: (connection: NWConnection, task: Task<Void, Never>)] = [:]
    private var stopping = false

    public init(host: String, port: UInt16, configuration: ParserConfiguration,
                allowedLoopbackOnly: Bool = false, expectedBearerToken: String? = nil) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port.rawValue != 0,
              IPv4Address(host) != nil || IPv6Address(host) != nil else {
            throw HTTPError(status: 400, message: "Expected an IP address and port 1...65535")
        }
        isLoopback = IPv4Address(host)?.isLoopback == true || IPv6Address(host)?.isLoopback == true
        framer = HTTPFramer(allowedLoopbackOnly: isLoopback || allowedLoopbackOnly,
                            expectedBearerToken: expectedBearerToken, boundHost: isLoopback ? host : nil)
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
        listener = try NWListener(using: parameters)
        parser = VisionParser(configuration: configuration)
    }

    public func start(onReady: @escaping @MainActor () -> Void,
                      onStop: @escaping @MainActor (NWError?) -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: onReady()
                case .failed(let error):
                    self?.stop()
                    onStop(error)
                case .cancelled: onStop(nil)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    public func stop() {
        stopping = true
        listener.cancel()
        for client in clients.values {
            client.task.cancel()
            client.connection.cancel()
        }
        clients.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        guard !stopping, clients.count < 32 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connection.start(queue: .global(qos: .userInitiated))
        let task = Task {
            let deadline = Task {
                try await Task.sleep(for: .seconds(60))
                clients[id]?.task.cancel()
                connection.cancel()
            }
            defer {
                deadline.cancel()
                connection.cancel()
                clients[id] = nil
            }
            await Self.serve(connection, parser: parser, framer: framer, limiter: limiter)
        }
        clients[id] = (connection, task)
    }

    private nonisolated static func serve(_ connection: NWConnection, parser: VisionParser,
                                          framer: HTTPFramer, limiter: ParseLimiter) async {
        do {
            try await exchange(parser: parser, framer: framer, limiter: limiter,
                               read: { try await receive(connection) },
                               write: { try await send($0, to: connection) })
        } catch {
            // Transport failure, timeout or server shutdown.
        }
    }

    nonisolated static func exchange(parser: VisionParser, framer: HTTPFramer = HTTPFramer(),
                                     limiter: ParseLimiter = ParseLimiter(),
                                     read: () async throws -> (Data, Bool),
                                     write: (Data) async throws -> Void) async throws {
        var framer = framer
        do {
            while true {
                try Task.checkCancellation()
                let (data, eof) = try await read()
                try Task.checkCancellation()
                let request = try framer.receive(data)
                if framer.sendContinue {
                    try await write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                }
                if let request {
                    let response = await HTTPResponse.handle(request, parser: parser, limiter: limiter)
                    try Task.checkCancellation()
                    try await write(response.wire)
                    return
                }
                if eof { throw HTTPError.badRequest }
            }
        } catch let error as HTTPError {
            try Task.checkCancellation()
            try await write(HTTPResponse(error).wire)
        }
    }

    private nonisolated static func receive(_ connection: NWConnection) async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, eof, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: (data ?? Data(), eof)) }
            }
        }
    }

    private nonisolated static func send(_ bytes: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
}
