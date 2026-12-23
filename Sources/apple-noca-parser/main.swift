import AppleNocaParserCore
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("apple-noca-parser: \(message)\n".utf8))
    exit(EXIT_FAILURE)
}

@MainActor
func serve(host: String, port: UInt16, configuration: ParserConfiguration) -> Never {
    let server: HTTPServer
    do {
        server = try HTTPServer(host: host, port: port, configuration: configuration)
    } catch {
        fail("cannot start listener: \(error)")
    }
    let signals = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { server.stop() }
        source.resume()
        return source
    }
    server.start {
        let address = host.contains(":") ? "[\(host)]" : host
        print("apple-noca-parser listening on http://\(address):\(port)")
    } onStop: { error in
        if let error { fail("listener failed: \(error)") }
        exit(EXIT_SUCCESS)
    }
    withExtendedLifetime(signals) { dispatchMain() }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let command = try CLI.parse(arguments: arguments)
    let info = arguments.first == "mcp" ? FileHandle.standardError : FileHandle.standardOutput
    switch command {
    case .help: try info.write(contentsOf: Data((CLI.help + "\n").utf8))
    case .version: try info.write(contentsOf: Data("apple-noca-parser \(ParserMetadata.version)\n".utf8))
    case let .serve(host, port, configuration): serve(host: host, port: port, configuration: configuration)
    case .parse: try await CLI.runParse(command)
    case .mcp(let configuration): try await MCPServer(configuration: configuration).runStdio()
    }
} catch {
    fail(error.localizedDescription)
}
