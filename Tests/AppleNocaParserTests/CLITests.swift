import CoreGraphics
import Foundation
import Testing
@testable import AppleNocaParserCore

func fixtureDetector(_ image: CGImage) throws -> ([Observation], [Observation]) {
    #expect(image.width == 1280 && image.height == 800)
    return ([Observation(box: Box(0.1, 0.2, 0.3, 0.3), confidence: 0.95, text: "Continue")], [])
}

func fixtureDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

@Test func httpDefaultsAndOptions() throws {
    guard case let .serve(host, port, defaults) = try CLI.parse(arguments: []) else {
        Issue.record("Expected default HTTP mode"); return
    }
    #expect(host == "127.0.0.1" && port == 8095)
    #expect(defaults.ocrLevel == .accurate && defaults.somFormat == .png)
    #expect(defaults.maxElements == 128 && !defaults.enableFMGuard)
    let args = ["--port", "9000", "--host", "::1", "--enable-fm-guard", "--ocr-level", "fast",
                "--som-format", "jpeg", "--max-elements", "20"]
    guard case let .serve(address, number, config) = try CLI.parse(arguments: args) else {
        Issue.record("Expected HTTP mode"); return
    }
    #expect(address == "::1" && number == 9000)
    #expect(config.ocrLevel == .fast && config.somFormat == .jpeg)
    #expect(config.maxElements == 20 && config.enableFMGuard)
    guard case .help = try CLI.parse(arguments: ["--help"]),
          case .version = try CLI.parse(arguments: ["--version"]) else { Issue.record("Expected help/version"); return }
    #expect(ParserMetadata.version == "0.2.0")
}

@Test(arguments: [
    ["--port", "0"], ["--port", "65536"], ["--host", "not-an-ip"], ["--max-elements", "0"],
    ["--port", "8095", "parse"], ["--fast"], ["parse"], ["parse", "a", "b"],
    ["parse", "--fast", "a", "--accurate"], ["parse", "a", "--ocr-level", "slow"],
    ["parse", "a", "--som", "--json"], ["parse", "--port", "1234", "a"],
    ["mcp", "--som-format", "jpeg"], ["mcp", "image.png"], ["mcp", "--max-elements", "-1"],
])
func badArguments(_ args: [String]) {
    #expect(throws: (any Error).self) { try CLI.parse(arguments: args) }
}

@Test(arguments: [("out.jpg", SoMFormat.jpeg), ("out.JPEG", .jpeg), ("out.png", .png), ("out", .png)])
func parseFlags(output: String, inferred: SoMFormat) throws {
    let args = ["parse", "--fast", "--som", output, "input.png", "--enable-fm-guard", "--json", "--max-elements", "7"]
    guard case let .parse(path, som, json, config, format) = try CLI.parse(arguments: args) else {
        Issue.record("Expected parse mode"); return
    }
    #expect(path == "input.png" && som == output && json)
    #expect(config.enableFMGuard && config.ocrLevel == .fast && config.maxElements == 7)
    #expect(format == nil && config.somFormat == inferred)
    guard case let .parse(_, _, _, explicit, chosen) = try CLI.parse(
        arguments: ["parse", "a", "--accurate", "--som", "out.jpg", "--som-format", "png"])
    else { Issue.record("Expected parse mode"); return }
    #expect(explicit.somFormat == .png && chosen == .png && explicit.ocrLevel == .accurate)
}

@Test func mcpFlags() throws {
    guard case .mcp(let defaults) = try CLI.parse(arguments: ["mcp"]),
          case .mcp(let custom) = try CLI.parse(arguments: ["mcp", "--ocr-level", "fast",
                                                          "--enable-fm-guard", "--max-elements", "12"])
    else { Issue.record("Expected MCP mode"); return }
    #expect(!defaults.enableFMGuard && defaults.ocrLevel == .accurate)
    #expect(custom.enableFMGuard && custom.ocrLevel == .fast && custom.maxElements == 12)
}

@Test func parseFileOutput() async throws {
    let dir = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appendingPathComponent("source.png")
    let output = dir.appendingPathComponent("nested/marks.png")
    let data = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    try data.write(to: input)
    let args = ["parse", "--ocr-level", "fast", input.path, "--som", output.path]
    let line = try await CLI.executeParse(CLI.parse(arguments: args + ["--json"]), detect: fixtureDetector)
    #expect(line.hasSuffix("\n") && !line.dropLast().contains("\n") && !line.contains("\\/"))
    let json = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(Set(json.keys) == ["omni_parser", "parsed_content_list", "som_path", "som_media_type", "latency",
                               "parse_ms", "element_count", "timings_ms", "engine", "fm_guard"])
    #expect(json["som_path"] as? String == output.path)
    #expect(json["element_count"] as? Int == 1)
    let marked = try Data(contentsOf: output)
    #expect(marked != data && marked.starts(with: [137, 80, 78, 71]))
    #expect(try VisionParser.decode(data: marked).width == 1280)
    let summary = try await CLI.executeParse(CLI.parse(arguments: args), detect: fixtureDetector)
    for part in ["1280×800", "1 element", "fast OCR", "ms total", "disabled", "0 flagged",
                 "#0 text", "[0.1000", "Continue", output.path] {
        #expect(summary.contains(part))
    }
    let bare = try CLI.parse(arguments: ["parse", input.path, "--json"])
    let compact = try await CLI.executeParse(bare, detect: fixtureDetector)
    #expect(!compact.contains("som_path") && !compact.contains("som_image_base64"))
    let jpeg = try await VisionParser().parseFile(at: input.path, includeSoM: true,
                                                  somFormatOverride: .jpeg, detect: fixtureDetector)
    #expect(jpeg.somImageData?.starts(with: [255, 216]) == true && jpeg.somMediaType == "image/jpeg")
}

@Test func fileErrors() async throws {
    let dir = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = dir.appendingPathComponent("missing.png").path
    await #expect(throws: ParserError.fileNotFound(missing)) {
        try await CLI.executeParse(CLI.parse(arguments: ["parse", missing]), detect: fixtureDetector)
    }
    await #expect(throws: ParserError.isDirectory(dir.path)) {
        try await VisionParser().parseFile(at: dir.path, includeSoM: false)
    }
    #expect(throws: ParserError.invalidImage) { try VisionParser.decode(data: Data()) }
}

@Test func privateOverlayAndInputAliases() async throws {
    let dir = try fixtureDirectory()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: dir) }
    let input = dir.appendingPathComponent("source.png")
    let hardLink = dir.appendingPathComponent("hard.png")
    let symlink = dir.appendingPathComponent("symbolic.png")
    let data = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    try data.write(to: input)
    try manager.linkItem(at: input, to: hardLink)
    try manager.createSymbolicLink(at: symlink, withDestinationURL: input)
    for output in [input, hardLink, symlink] {
        let command = try CLI.parse(arguments: ["parse", input.path, "--som", output.path])
        do {
            _ = try await CLI.executeParse(command, detect: fixtureDetector)
            Issue.record("Accepted an alias of the input image")
        } catch {
            #expect(error.localizedDescription.contains("--som"))
        }
        #expect(try Data(contentsOf: output) == data)
        #expect(try Data(contentsOf: input) == data)
    }

    let output = dir.appendingPathComponent("marks.png")
    let command = try CLI.parse(arguments: ["parse", input.path, "--som", output.path])
    for _ in 0..<2 {
        _ = try await CLI.executeParse(command, detect: fixtureDetector)
        let attributes = try manager.attributesOfItem(atPath: output.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: output.path)
    }
}

@Test func rejectLargeAndNonregularFiles() async throws {
    let dir = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("oversized.png")
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 64 * 1024 * 1024 + 1)
    try handle.close()
    await #expect(throws: ParserError.fileTooLarge(file.path)) {
        try await VisionParser().parseFile(at: file.path, includeSoM: false)
    }
    let fifo = dir.appendingPathComponent("fifo").path
    try #require(mkfifo(fifo, 0o600) == 0)
    await #expect(throws: ParserError.unreadable(fifo)) {
        try await VisionParser().parseFile(at: fifo, includeSoM: false)
    }
}
