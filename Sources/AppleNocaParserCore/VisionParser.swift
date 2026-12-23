import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct VisionParser: Sendable {
    private let configuration: ParserConfiguration

    public init(configuration: ParserConfiguration = ParserConfiguration()) {
        self.configuration = configuration
    }

    public static func decode(_ string: String) throws -> CGImage {
        var payload = string[...]
        if string.prefix(5).lowercased() == "data:" {
            guard let comma = string.firstIndex(of: ",") else { throw ParserError.invalidImage }
            let prefix = string[..<comma].lowercased()
            guard prefix.hasPrefix("data:image/"), prefix.hasSuffix(";base64") else {
                throw ParserError.invalidImage
            }
            payload = string[string.index(after: comma)...]
        }
        guard let data = Data(base64Encoded: String(payload)) else { throw ParserError.invalidImage }
        return try decode(data: data)
    }

    private static let pngEnd: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]

    public static func decode(data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              (type == UTType.png.identifier && data.suffix(pngEnd.count).elementsEqual(pngEnd)) ||
              (type == UTType.jpeg.identifier && data.suffix(2).elementsEqual([0xff, 0xd9])),
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { throw ParserError.invalidImage }
        // Bound decompressed memory independently of the HTTP body limit.
        guard width <= 64_000_000 / height else { throw ParserError.imageTooLarge }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ParserError.invalidImage }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return try upright(image, orientation: orientation)
    }

    // EXIF describes the displayed image. Apply its rotation and reflection once,
    // in Core Graphics' y-up coordinates, before sharing pixels with Vision and SoM.
    private static func upright(_ image: CGImage, orientation: Int) throws -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let transform: CGAffineTransform
        switch orientation {
        case 1: return image
        case 2: transform = .init(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: transform = .init(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: transform = .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: transform = .init(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: transform = .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: transform = .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: transform = .init(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: throw ParserError.invalidImage
        }
        let swapped = orientation >= 5
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: swapped ? image.height : image.width,
                                      height: swapped ? image.width : image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ParserError.invalidImage }
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let result = context.makeImage() else { throw ParserError.invalidImage }
        return result
    }

    private func detect(_ image: CGImage) throws -> ([Observation], [Observation]) {
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = configuration.ocrLevel == .accurate ? .accurate : .fast
        ocr.usesLanguageCorrection = true
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 64
        rectangles.minimumSize = 0.015
        rectangles.minimumAspectRatio = 0.05
        rectangles.maximumAspectRatio = 1
        rectangles.minimumConfidence = 0.35
        rectangles.quadratureTolerance = 15
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([ocr, rectangles])
        let texts = (ocr.results ?? []).compactMap { result -> Observation? in
            guard let best = result.topCandidates(1).first else { return nil }
            return Observation(box: Box(vision: result.boundingBox), confidence: Double(best.confidence),
                               text: best.string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let boxes = (rectangles.results ?? []).map {
            Observation(box: Box(vision: $0.boundingBox), confidence: Double($0.confidence))
        }
        return (texts, boxes)
    }

    /// Parse a NOCA request body and return the complete JSON response body.
    public func parse(body: Data) async throws -> Data {
        try await parse(body: body, detect: detect)
    }

    typealias Detector = (CGImage) throws -> ([Observation], [Observation])

    func parse(body: Data, detect: Detector) async throws -> Data {
        let start = DispatchTime.now().uptimeNanoseconds
        let request = try JSONDecoder().decode(ParseRequest.self, from: body)
        return try await process(Self.decode(request.image), start: start, includeSoM: request.includeSom ?? true,
                                 format: configuration.somFormat, inlineImage: true, detect: detect).jsonData
    }

    public func parseImageData(_ data: Data, includeSoM: Bool) async throws -> ParsedDocument {
        let start = DispatchTime.now().uptimeNanoseconds
        return try await process(Self.decode(data: data), start: start, includeSoM: includeSoM,
                                 format: configuration.somFormat, detect: detect)
    }

    public func parseFile(at path: String, includeSoM: Bool,
                          somFormatOverride: SoMFormat? = nil) async throws -> ParsedDocument {
        try await parseFile(at: path, includeSoM: includeSoM, somFormatOverride: somFormatOverride, detect: nil)
    }

    func parseFile(at path: String, includeSoM: Bool, somFormatOverride: SoMFormat? = nil,
                   somPath: String? = nil, detect: Detector?) async throws -> ParsedDocument {
        let data = try Self.readFile(displayPath: path)
        let start = DispatchTime.now().uptimeNanoseconds
        return try await process(Self.decode(data: data), start: start, includeSoM: includeSoM,
                                 format: somFormatOverride ?? configuration.somFormat,
                                 somPath: somPath, detect: detect ?? self.detect)
    }

    private static func readFile(displayPath: String) throws -> Data {
        let limit = 64 * 1024 * 1024
        guard !displayPath.utf8.contains(0) else { throw ParserError.unreadable(displayPath) }
        let path = (displayPath as NSString).expandingTildeInPath
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { throw ParserError.fileNotFound(displayPath) }
            throw ParserError.unreadable(displayPath)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ParserError.unreadable(displayPath) }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: throw ParserError.isDirectory(displayPath)
        case S_IFREG: break
        default: throw ParserError.unreadable(displayPath)
        }
        guard info.st_size <= limit else { throw ParserError.fileTooLarge(displayPath) }

        // The file can grow after fstat. Probe one byte beyond the limit at most.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            try Task.checkCancellation()
            let count = min(buffer.count, limit - data.count + 1)
            let n = Darwin.read(fd, &buffer, count)
            if n == 0 { return data }
            if n < 0 {
                if errno == EINTR { continue }
                throw ParserError.unreadable(displayPath)
            }
            guard n <= limit - data.count else { throw ParserError.fileTooLarge(displayPath) }
            data.append(buffer, count: n)
        }
    }

    private func process(_ image: CGImage, start: UInt64, includeSoM: Bool, format: SoMFormat,
                         inlineImage: Bool = false, somPath: String? = nil,
                         detect: Detector) async throws -> ParsedDocument {
        var last = start
        func elapsed() -> Double {
            let now = DispatchTime.now().uptimeNanoseconds
            defer { last = now }
            return Double(now - last) / 1_000_000
        }

        var times = Timings()
        let size = ImageSize(width: image.width, height: image.height)
        times.decodeMs = elapsed()
        try Task.checkCancellation()
        let (texts, rectangles) = try autoreleasepool { try detect(image) }
        times.visionMs = elapsed()
        var elements = Fusion.merge(texts: texts, rectangles: rectangles, size: size, limit: configuration.maxElements)
        times.mergeMs = elapsed()

        try Task.checkCancellation()
        var report = GuardReport(enabled: false, status: "disabled")
        if configuration.enableFMGuard {
            report = await FMGuard.assess(&elements)
            times.fmGuardMs = elapsed()
        }
        try Task.checkCancellation()
        var som: Data?
        var base64: String?
        if includeSoM {
            try autoreleasepool {
                let data = try SoMRenderer.render(image, elements: elements, format: format)
                if inlineImage { base64 = data.base64EncodedString() }
                else { som = data }
            }
            times.somMs = elapsed()
        }
        times.totalMs = Double(last - start) / 1_000_000
        let response = ParseResponse(
            omniParser: .init(parsedContentList: elements, imageSize: size),
            parsedContentList: elements, somImageBase64: base64,
            somMediaType: "image/\(format.rawValue)", somPath: somPath,
            latency: times.totalMs / 1000, parseMs: times.totalMs, elementCount: elements.count,
            timingsMs: times, fmGuard: report)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = .withoutEscapingSlashes
        return ParsedDocument(jsonData: try encoder.encode(response), somImageData: som, response: response)
    }
}
