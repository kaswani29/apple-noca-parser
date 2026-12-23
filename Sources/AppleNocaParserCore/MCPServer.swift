import Foundation

public struct MCPServer: Sendable {
    private typealias Object = [String: Any]
    typealias ParseFile = @Sendable (String, Bool, ParserConfiguration) async throws -> ParsedDocument
    typealias CaptureScreen = @Sendable (URL) throws -> String

    private let configuration: ParserConfiguration
    private let parseFile: ParseFile
    private let captureScreen: CaptureScreen

    public init(configuration: ParserConfiguration = ParserConfiguration()) {
        self.init(configuration: configuration, captureScreen: Self.capture)
    }

    init(configuration: ParserConfiguration = ParserConfiguration(),
         captureScreen: @escaping CaptureScreen = Self.capture,
         parseFile: @escaping ParseFile = { path, draw, config in
             try await VisionParser(configuration: config).parseFile(at: path, includeSoM: draw)
         }) {
        self.configuration = configuration
        self.captureScreen = captureScreen
        self.parseFile = parseFile
    }

    public func runStdio() async throws {
        while let line = readLine() {
            guard var data = try await handleLine(line) else { continue }
            data.append(0x0A)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    /// Return a single unframed response, or nil for notifications and blank lines.
    func handleLine(_ line: String) async throws -> Data? {
        guard !line.allSatisfy(\.isWhitespace) else { return nil }
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
        } catch {
            return try Self.failure(-32700, "Parse error")
        }
        guard let request = value as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            return try Self.failure(-32600, "Invalid Request")
        }
        // A missing id is a notification. An explicit JSON null is a request.
        guard let id = request["id"] else { return nil }
        guard id is String || id is NSNull || Self.isInteger(id) else {
            return try Self.failure(-32600, "Invalid Request")
        }
        guard let params = (request["params"] ?? Object()) as? Object else {
            return try Self.failure(-32602, "Expected an object for params", id: id)
        }

        let info: Object = ["name": "apple-noca-parser", "version": ParserMetadata.version]
        let capabilities: Object = ["tools": Object()]
        let result: Object
        switch method {
        case "initialize":
            result = ["protocolVersion": "2025-11-25", "capabilities": capabilities, "serverInfo": info]
        case "server/discover":
            result = ["supportedVersions": ["2026-07-28", "2025-11-25"],
                      "capabilities": capabilities, "serverInfo": info]
        case "ping": result = [:]
        case "tools/list": result = ["tools": Self.tools]
        case "tools/call":
            guard let name = params["name"] as? String,
                  name == "parse_screenshot" || name == "capture_and_parse_screen",
                  let args = (params["arguments"] ?? Object()) as? Object else {
                return try Self.failure(-32602, "Expected a known tool name and object arguments", id: id)
            }
            result = await call(name, arguments: args)
        default: return try Self.failure(-32601, "Method not found", id: id)
        }
        return try Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func isInteger(_ value: Any) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return !CFNumberIsFloatType(number)
    }

    private static func encode(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes)
    }

    private static func failure(_ code: Int, _ message: String, id: Any = NSNull()) throws -> Data {
        try encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static var tools: [Object] {
        var properties: Object = [
            "mode": ["type": "string", "enum": ["fast", "accurate"], "description": "Override the OCR level."],
            "draw_som": ["type": "boolean", "default": false, "description": "Return a numbered PNG overlay."],
            "enable_risk_guard": ["type": "boolean", "description": "Override the Foundation Models risk guard."],
        ]
        let capture: Object = [
            "name": "capture_and_parse_screen", "description": "Capture the current Mac screen and parse its UI.",
            "inputSchema": ["type": "object", "properties": properties],
        ]
        properties["image_path"] = ["type": "string", "description": "Path to a local PNG or JPEG screenshot."]
        let file: Object = [
            "name": "parse_screenshot", "description": "Extract UI elements and normalized bounds from a screenshot.",
            "inputSchema": ["type": "object", "properties": properties, "required": ["image_path"]],
        ]
        return [file, capture]
    }

    private func call(_ name: String, arguments args: Object) async -> Object {
        func toolError(_ message: String) -> Object {
            ["isError": true, "content": [["type": "text", "text": message]]]
        }
        var config = configuration
        config.somFormat = .png
        if let mode = args["mode"] {
            guard let text = mode as? String, let level = OCRLevel(rawValue: text) else {
                return toolError("mode must be fast or accurate")
            }
            config.ocrLevel = level
        }
        for key in ["draw_som", "enable_risk_guard"] {
            if let value = args[key], CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() {
                return toolError("\(key) must be a boolean")
            }
        }
        config.enableFMGuard = args["enable_risk_guard"] as? Bool ?? config.enableFMGuard
        let draw = args["draw_som"] as? Bool ?? false
        do {
            let document: ParsedDocument
            if name == "parse_screenshot" {
                guard let path = args["image_path"] as? String,
                      !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !path.contains("\0")
                else { return toolError("image_path must be a non-empty local PNG or JPEG path") }
                document = try await parseFile(path, draw, config)
            } else {
                document = try await captureAndParse(draw: draw, configuration: config)
            }
            var content = [["type": "text", "text": String(decoding: document.jsonData, as: UTF8.self)]]
            if draw, let image = document.somImageData {
                content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/png"])
            }
            return ["content": content]
        } catch {
            return toolError(error.localizedDescription)
        }
    }

    private struct CaptureError: LocalizedError {
        let detail: String
        var errorDescription: String? {
            "screencapture failed (\(detail)). Enable Screen Recording for the host app in " +
            "System Settings > Privacy & Security > Screen & System Audio Recording."
        }
    }

    private func captureAndParse(draw: Bool, configuration: ParserConfiguration) async throws -> ParsedDocument {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // Also remove any additional images produced on multi-display systems.
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent("screen.png")
        let diagnostics: String
        do {
            diagnostics = try captureScreen(file)
        } catch {
            throw CaptureError(detail: error.localizedDescription)
        }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw CaptureError(detail: "missing or empty screenshot. \(diagnostics)")
        }
        return try await parseFile(file.path, draw, configuration)
    }

    private static func capture(_ file: URL) throws -> String {
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-t", "png", file.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "screencapture", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "exit \(process.terminationStatus) \(detail)"])
        }
        return detail
    }
}
