import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct VisionParser: Sendable {
    private let configuration: ParserConfiguration

    public init(configuration: ParserConfiguration = ParserConfiguration()) {
        self.configuration = configuration
    }

    static func decode(_ string: String) throws -> CGImage {
        var payload = string[...]
        if string.prefix(5).lowercased() == "data:" {
            guard let comma = string.firstIndex(of: ",") else { throw ParserError.invalidImage }
            let prefix = string[..<comma].lowercased()
            guard prefix.hasPrefix("data:image/"), prefix.hasSuffix(";base64") else {
                throw ParserError.invalidImage
            }
            payload = string[string.index(after: comma)...]
        }
        guard let data = Data(base64Encoded: String(payload)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.jpeg.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { throw ParserError.invalidImage }
        // Bound decompressed memory independently of the HTTP body limit.
        guard width <= 64_000_000 / height else { throw ParserError.imageTooLarge }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ParserError.invalidImage }
        return image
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

    func parse(body: Data, detect: (CGImage) throws -> ([Observation], [Observation])) async throws -> Data {
        let start = DispatchTime.now().uptimeNanoseconds
        var last = start
        func elapsed() -> Double {
            let now = DispatchTime.now().uptimeNanoseconds
            defer { last = now }
            return Double(now - last) / 1_000_000
        }

        var times = Timings()
        let request = try JSONDecoder().decode(ParseRequest.self, from: body)
        let image = try Self.decode(request.image)
        let size = ImageSize(width: image.width, height: image.height)
        times.decodeMs = elapsed()
        let (texts, rectangles) = try autoreleasepool { try detect(image) }
        times.visionMs = elapsed()
        var elements = Fusion.merge(texts: texts, rectangles: rectangles, size: size, limit: configuration.maxElements)
        times.mergeMs = elapsed()

        var report = GuardReport(enabled: false, status: "disabled")
        if configuration.enableFMGuard {
            report = await FMGuard.assess(&elements)
            times.fmGuardMs = elapsed()
        }
        var som: String?
        if request.includeSom ?? true {
            som = try autoreleasepool {
                try SoMRenderer.render(image, elements: elements, format: configuration.somFormat).base64EncodedString()
            }
            times.somMs = elapsed()
        }
        times.totalMs = Double(last - start) / 1_000_000
        let response = ParseResponse(
            omniParser: .init(parsedContentList: elements, imageSize: size),
            parsedContentList: elements, somImageBase64: som,
            somMediaType: "image/\(configuration.somFormat.rawValue)",
            latency: times.totalMs / 1000, parseMs: times.totalMs, elementCount: elements.count,
            timingsMs: times, fmGuard: report)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(response)
    }
}
