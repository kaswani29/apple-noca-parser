import AppleNocaParserCore
import Foundation
import Network

let version = "1.0.0"
let help = """
Usage: apple-noca-parser [options]

  --host <ip>                  Listen address (default 127.0.0.1)
  --port <port>                TCP port (default 8095)
  --enable-fm-guard            Assess risky actions with Apple Foundation Models
  --som-format png|jpeg        Set-of-Mark image format (default png)
  --ocr-level accurate|fast    Vision text recognition level (default accurate)
  --max-elements <N>           Positive element limit (default 128)
  --help                       Show this help
  --version                    Show version
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("apple-noca-parser: \(message)\n".utf8))
    exit(EXIT_FAILURE)
}

var host = "127.0.0.1"
var port: UInt16 = 8095
var config = ParserConfiguration()
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let flag = arguments.next() {
    switch flag {
    case "--help", "-h":
        print(help)
        exit(EXIT_SUCCESS)
    case "--version":
        print("apple-noca-parser \(version)")
        exit(EXIT_SUCCESS)
    case "--host":
        guard let value = arguments.next(), IPv4Address(value) != nil || IPv6Address(value) != nil
        else { fail("--host requires an IP address") }
        host = value
    case "--port":
        guard let value = arguments.next(), let n = UInt16(value), n > 0
        else { fail("--port requires an integer from 1 to 65535") }
        port = n
    case "--enable-fm-guard":
        config.enableFMGuard = true
    case "--som-format":
        guard let value = arguments.next(), let format = SoMFormat(rawValue: value)
        else { fail("--som-format requires png or jpeg") }
        config.somFormat = format
    case "--ocr-level":
        guard let value = arguments.next(), let level = OCRLevel(rawValue: value)
        else { fail("--ocr-level requires accurate or fast") }
        config.ocrLevel = level
    case "--max-elements":
        guard let value = arguments.next(), let n = Int(value), n > 0
        else { fail("--max-elements requires a positive integer") }
        config.maxElements = n
    default: fail("unknown option \(flag). See --help")
    }
}

let server: HTTPServer
do {
    server = try HTTPServer(host: host, port: port, configuration: config)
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
dispatchMain()
