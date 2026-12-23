import Darwin
import Foundation
import Network

public enum CLICommand: Sendable {
    case help, version
    case serve(host: String, port: UInt16, configuration: ParserConfiguration)
    case parse(imagePath: String, somOutputPath: String?, json: Bool,
               configuration: ParserConfiguration, explicitSoMFormat: SoMFormat?)
    case mcp(configuration: ParserConfiguration)
}

public enum CLI {
    public static let help = """
    Usage: apple-noca-parser [options]                 Start the NOCA HTTP server
           apple-noca-parser parse <image_path> [options]
           apple-noca-parser mcp [options]             Serve MCP over stdin/stdout

    All modes:
      --ocr-level accurate|fast    Vision recognition level (default accurate)
      --max-elements <N>           Positive element limit (default 128)
      --enable-fm-guard            Assess risky actions with Apple Foundation Models
      --help, -h                   Show this help
      --version                    Show version

    HTTP (default):
      --host <ip>                  Listen address (default 127.0.0.1)
      --port <port>                TCP port (default 8095)

    HTTP and parse:
      --som-format png|jpeg        Set-of-Mark format (default png, inferred for --som)

    Parse a PNG or JPEG:
      --som <out_path>             Save annotated image (.jpg/.jpeg selects JPEG)
      --fast | --accurate          Shorthand for --ocr-level
      --json                       Print compact JSON instead of a summary
    """

    private struct UsageError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// Arguments exclude the executable name.
    public static func parse(arguments: [String]) throws -> CLICommand {
        let parse = arguments.first == "parse", mcp = arguments.first == "mcp"
        let http = !parse && !mcp
        var args = arguments.dropFirst(http ? 0 : 1).makeIterator()
        var host = "127.0.0.1", port: UInt16 = 8095
        var config = ParserConfiguration()
        var image: String?, output: String?, json = false
        var format: SoMFormat?, level: OCRLevel?

        while let flag = args.next() {
            switch flag {
            case "--help", "-h": return .help
            case "--version": return .version
            case "--host" where http:
                guard let value = args.next(), IPv4Address(value) != nil || IPv6Address(value) != nil
                else { throw UsageError("--host requires an IP address") }
                host = value
            case "--port" where http:
                guard let value = args.next(), let n = UInt16(value), n > 0
                else { throw UsageError("--port requires an integer from 1 to 65535") }
                port = n
            case "--enable-fm-guard":
                config.enableFMGuard = true
            case "--som-format" where !mcp:
                guard let value = args.next(), let choice = SoMFormat(rawValue: value)
                else { throw UsageError("--som-format requires png or jpeg") }
                format = choice
                config.somFormat = choice
            case "--ocr-level",
                 "--fast" where parse, "--accurate" where parse:
                let value = flag == "--ocr-level" ? args.next() : String(flag.dropFirst(2))
                guard let value, let choice = OCRLevel(rawValue: value)
                else { throw UsageError("--ocr-level requires accurate or fast") }
                if parse, let level, level != choice {
                    throw UsageError("Conflicting OCR levels. Choose either --fast or --accurate.")
                }
                level = choice
                config.ocrLevel = choice
            case "--max-elements":
                guard let value = args.next(), let n = Int(value), n > 0
                else { throw UsageError("--max-elements requires a positive integer") }
                config.maxElements = n
            case "--som" where parse:
                guard let path = args.next(), !path.isEmpty, !path.hasPrefix("-")
                else { throw UsageError("--som requires an output path") }
                output = (path as NSString).expandingTildeInPath
            case "--json" where parse:
                json = true
            default:
                guard parse, !flag.hasPrefix("-") else { throw UsageError("unknown option \(flag). See --help") }
                guard image == nil else { throw UsageError("parse accepts only one image path") }
                image = flag
            }
        }
        if mcp { return .mcp(configuration: config) }
        if http { return .serve(host: host, port: port, configuration: config) }
        guard let image, !image.isEmpty else { throw UsageError("parse requires an image path") }
        if format == nil, let output, ["jpg", "jpeg"].contains((output as NSString).pathExtension.lowercased()) {
            config.somFormat = .jpeg
        }
        return .parse(imagePath: image, somOutputPath: output, json: json,
                      configuration: config, explicitSoMFormat: format)
    }

    public static func runParse(_ command: CLICommand) async throws {
        let output = try await executeParse(command)
        try FileHandle.standardOutput.write(contentsOf: Data(output.utf8))
    }

    private static func writeOverlay(_ data: Data, to url: URL, input: String) throws {
        var source = stat(), destination = stat()
        guard stat(input, &source) == 0 else { throw UsageError("Cannot verify the input image before writing --som") }
        if stat(url.path, &destination) == 0 {
            guard source.st_dev != destination.st_dev || source.st_ino != destination.st_ino else {
                throw UsageError("--som output must differ from the input image")
            }
        } else if errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // Publish an already-private file atomically, with no world-readable window.
        var temporary = Array(url.deletingLastPathComponent().appendingPathComponent(".som.XXXXXX").path.utf8CString)
        let fd = mkstemp(&temporary)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try handle.close()
            guard rename(temporary, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    static func executeParse(_ command: CLICommand, detect: VisionParser.Detector? = nil) async throws -> String {
        guard case let .parse(path, output, json, config, format) = command
        else { throw UsageError("Expected a parse command") }
        let doc = try await VisionParser(configuration: config).parseFile(
            at: path, includeSoM: output != nil, somFormatOverride: format, somPath: output, detect: detect)
        if let output, let data = doc.somImageData {
            let url = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeOverlay(data, to: url, input: (path as NSString).expandingTildeInPath)
        }
        if json { return String(decoding: doc.jsonData, as: UTF8.self) + "\n" }

        let result = doc.response, size = result.omniParser.imageSize
        let t = result.timingsMs, guardInfo = result.fmGuard
        let noun = result.elementCount == 1 ? "element" : "elements"
        var lines = [
            "\(size.width)×\(size.height) · \(result.elementCount) \(noun) · \(config.ocrLevel.rawValue) OCR",
            String(format: "%.1f ms total (decode %.1f, Vision %.1f, merge %.1f, guard %.1f, SoM %.1f)",
                   t.totalMs, t.decodeMs, t.visionMs, t.mergeMs, t.fmGuardMs, t.somMs),
            "fm_guard: \(guardInfo.status) · \(guardInfo.flaggedIds.count) flagged",
        ]
        if let output { lines.append("SoM: \(output)") }
        for element in result.parsedContentList {
            let box = element.bbox
            let bounds = String(format: "[%.4f, %.4f, %.4f, %.4f]", box.x1, box.y1, box.x2, box.y2)
            let risk = element.risk.flatMap { $0 == "none" ? nil : " [\($0.uppercased())]" } ?? ""
            let label = element.content.split(whereSeparator: \.isNewline).joined(separator: " ")
            lines.append("#\(element.id) \(element.type.rawValue) \(bounds) \(label)\(risk)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
