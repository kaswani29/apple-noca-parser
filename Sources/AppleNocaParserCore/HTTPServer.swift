import Foundation
import Network

/// The main actor owns the listener and connection registry. Each HTTP exchange
/// runs independently off the main actor, including Vision and image encoding.
@MainActor
public final class HTTPServer {
    private let listener: NWListener
    private let parser: VisionParser
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var stopping = false

    public init(host: String, port: UInt16, configuration: ParserConfiguration) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port.rawValue != 0,
              IPv4Address(host) != nil || IPv6Address(host) != nil else {
            throw HTTPError(status: 400, message: "Expected an IP address and port 1...65535")
        }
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
        for connection in clients.values { connection.cancel() }
        clients.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        guard !stopping else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        clients[id] = connection
        connection.start(queue: .global(qos: .userInitiated))
        Task {
            await Self.serve(connection, parser: parser)
            clients[id] = nil
        }
    }

    private nonisolated static func serve(_ connection: NWConnection, parser: VisionParser) async {
        let deadline = Task {
            try await Task.sleep(for: .seconds(60))
            connection.cancel()
        }
        defer {
            deadline.cancel()
            connection.cancel()
        }
        do {
            try await exchange(parser: parser, read: { try await receive(connection) },
                               write: { try await send($0, to: connection) })
        } catch {
            // Transport failure. The peer may already have disconnected.
        }
    }

    nonisolated static func exchange(parser: VisionParser, read: () async throws -> (Data, Bool),
                                     write: (Data) async throws -> Void) async throws {
        var framer = HTTPFramer()
        do {
            while true {
                let (data, eof) = try await read()
                let request = try framer.receive(data)
                if framer.sendContinue {
                    try await write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                }
                if let request {
                    let response = await HTTPResponse.handle(request, parser: parser)
                    try await write(response.wire)
                    return
                }
                if eof { throw HTTPError.badRequest }
            }
        } catch let error as HTTPError {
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
