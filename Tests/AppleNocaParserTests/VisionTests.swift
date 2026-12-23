import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AppleNocaParserCore

func screenshot() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
    context.setStrokeColor(CGColor(gray: 0, alpha: 1))
    context.stroke(CGRect(x: 90, y: 540, width: 340, height: 96), width: 4)
    let style: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 44, nil)
    ]
    for (label, y) in [("Account Settings", 700), ("Continue", 575)] {
        context.textPosition = CGPoint(x: 150, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: style)), context)
    }
    return try #require(context.makeImage())
}

private func canAllocateVisionSurface() -> Bool {
    var buffer: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    return CVPixelBufferCreate(kCFAllocatorDefault, 410, 256, kCVPixelFormatType_32BGRA,
                               attrs, &buffer) == kCVReturnSuccess
}

@Test(.enabled(if: canAllocateVisionSurface(), "Vision requires IOSurface-backed Core Video buffers"))
func visionAndSoM() async throws {
    let input = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    let body = try JSONEncoder().encode(["image": input.base64EncodedString()])
    let output = try await VisionParser().parse(body: body)
    let json = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
    let wrapper = try #require(json["omni_parser"] as? [String: Any])
    #expect(wrapper["image_size"] as? [String: Int] == ["width": 1280, "height": 800])
    let items = try #require(json["parsed_content_list"] as? [[String: Any]])
    #expect(items as NSArray == wrapper["parsed_content_list"] as? NSArray)
    #expect(items.contains { ($0["content"] as? String)?.lowercased().contains("continue") == true })
    #expect(json["element_count"] as? Int == items.count)
    #expect(items.compactMap { $0["id"] as? Int } == Array(items.indices))
    #expect(json["som_media_type"] as? String == "image/png")
    let encoded = try #require(json["som_image_base64"] as? String)
    let image = try VisionParser.decode(encoded)
    #expect(image.width == 1280 && image.height == 800)
    #expect(encoded != input.base64EncodedString())
}

@Test(arguments: [true, false])
func responseContract(includeSoM: Bool) async throws {
    let input = try SoMRenderer.render(screenshot(), elements: [], format: .jpeg)
    let payload: [String: Any] = [
        "image": "data:image/jpeg;base64," + input.base64EncodedString(),
        "model": "noca/parser", "include_som": includeSoM,
    ]
    var config = ParserConfiguration()
    config.somFormat = .jpeg
    let output = try await VisionParser(configuration: config).parse(body: JSONSerialization.data(withJSONObject: payload)) { image in
        #expect(image.width == 1280 && image.height == 800)
        return ([Observation(box: Box(0.13, 0.24, 0.27, 0.28), confidence: 0.9, text: "Continue")],
                [Observation(box: Box(0.07, 0.2, 0.34, 0.33), confidence: 1)])
    }
    let json = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
    let wrapper = try #require(json["omni_parser"] as? [String: Any])
    let items = try #require(json["parsed_content_list"] as? [[String: Any]])
    #expect(items as NSArray == wrapper["parsed_content_list"] as? NSArray)
    #expect(wrapper["image_size"] as? [String: Int] == ["width": 1280, "height": 800])
    #expect(items.first?["source"] as? String == "apple_vision_fused")
    #expect(items.first?["bbox"] as? [Double] == [0.07, 0.2, 0.34, 0.33])
    #expect(items.first?["risk"] == nil)
    #expect(json["element_count"] as? Int == 1)
    #expect(json["engine"] as? String == "apple-vision-ane")
    let guardInfo = try #require(json["fm_guard"] as? [String: Any])
    #expect(guardInfo["flagged_ids"] as? [Int] == [])
    #expect(guardInfo["status"] as? String == "disabled")
    let times = try #require(json["timings_ms"] as? [String: Double])
    #expect(Set(times.keys) == ["decode_ms", "vision_ms", "merge_ms", "fm_guard_ms", "som_ms", "total_ms"])
    let total = try #require(times["total_ms"])
    #expect(total == json["parse_ms"] as? Double)
    let latency = try #require(json["latency"] as? Double)
    #expect(abs(total / 1000 - latency) < 1e-9)
    #expect(json["som_media_type"] as? String == "image/jpeg")
    if includeSoM {
        let encoded = try #require(json["som_image_base64"] as? String)
        #expect(encoded.hasPrefix("/9j/"))
        let result = try VisionParser.decode(encoded)
        #expect(result.width == 1280 && result.height == 800)
    } else {
        #expect(json["som_image_base64"] == nil)
        #expect(times["som_ms"] == 0)
    }
}

@Test func defaultPNGAndGuardAvailability() async throws {
    let input = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    let request = try JSONEncoder().encode(["image": input.base64EncodedString()])
    var config = ParserConfiguration()
    config.enableFMGuard = true
    let data = try await VisionParser(configuration: config).parse(body: request) { _ in ([], []) }
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["som_media_type"] as? String == "image/png")
    #expect((json["som_image_base64"] as? String)?.hasPrefix("iVBOR") == true)
    let report = try #require(json["fm_guard"] as? [String: Any])
    #expect(report["enabled"] as? Bool == true)
    #expect(report["used"] as? Bool == false)
    #expect(report["status"] as? String != nil)
}

@Test func coloredMarksUseTopLeftOrigin() throws {
    let elements = [
        Element(type: .button, bbox: Box(0.5, 0.1, 0.8, 0.2), interactivity: true,
                content: "Delete", source: .fused, confidence: 1, risk: "high"),
        Element(id: 1, type: .button, bbox: Box(0.5, 0.8, 0.8, 0.9), interactivity: true,
                content: "Back", source: .fused, confidence: 1),
    ]
    let png = try SoMRenderer.render(screenshot(), elements: elements, format: .png)
    let image = try VisionParser.decode(png.base64EncodedString())
    func pixel(y: Int) throws -> [UInt8] {
        let crop = try #require(image.cropping(to: CGRect(x: 750, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }
    let top = try pixel(y: 80), bottom = try pixel(y: 640)
    #expect(top[0] > top[2])
    #expect(bottom[2] > bottom[0])
}

@Test(arguments: [(8, 8), (1, 16), (18, 1)])
func tinyBadges(width: Int, height: Int) throws {
    let image = try #require(screenshot().cropping(to: CGRect(x: 0, y: 0, width: width, height: height)))
    let element = Element(type: .button, bbox: Box(0, 0, 1, 1), interactivity: true,
                          content: "OK", source: .fused, confidence: 1)
    let marked = try SoMRenderer.render(image, elements: [element], format: .png)
    let decoded = try VisionParser.decode(data: marked)
    #expect(decoded.width == width && decoded.height == height)
}

@Test(arguments: [SoMFormat.png, .jpeg])
func requireImageTerminator(format: SoMFormat) throws {
    let data = try SoMRenderer.render(screenshot(), elements: [], format: format)
    _ = try VisionParser.decode(data: data)
    for count in [1, format == .png ? 12 : 2] {
        #expect(throws: ParserError.invalidImage) { try VisionParser.decode(data: data.dropLast(count)) }
    }
    var changed = data
    changed[changed.endIndex - 1] ^= 1
    #expect(throws: ParserError.invalidImage) { try VisionParser.decode(data: changed) }
}

@Test(arguments: [
    (1, [0, 1, 2, 3]), (2, [1, 0, 3, 2]), (3, [3, 2, 1, 0]), (4, [2, 3, 0, 1]),
    (5, [0, 2, 1, 3]), (6, [2, 0, 3, 1]), (7, [3, 1, 2, 0]), (8, [1, 3, 0, 2]),
])
func uprightJPEG(orientation: Int, quadrants: [Int]) throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 180, height: 120, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    // Four distinct shades distinguish a clockwise turn from a reflection or a dimension swap.
    let shades = [30, 95, 160, 225]
    for (i, shade) in shades.enumerated() {
        let gray = CGFloat(shade) / 255
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: (i % 2) * 90, y: (1 - i / 2) * 60, width: 90, height: 60))
    }
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    let properties = [kCGImagePropertyOrientation: orientation] as CFDictionary
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties)
    try #require(CGImageDestinationFinalize(destination))

    let image = try VisionParser.decode(data: data as Data)
    #expect(image.width == (orientation >= 5 ? 120 : 180))
    #expect(image.height == (orientation >= 5 ? 180 : 120))
    let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
        bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for (index, quadrant) in quadrants.enumerated() {
        let x = (2 * (index % 2) + 1) * image.width / 4
        let y = (2 * (index / 2) + 1) * image.height / 4
        let crop = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        pixel.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let actual = try #require(pixel.data?.load(as: UInt8.self))
        #expect(abs(Int(actual) - shades[quadrant]) < 10)
    }
}

@Test func cancellationAfterDetection() async throws {
    let image = try SoMRenderer.render(screenshot(), elements: [], format: .png)
    let body = try JSONEncoder().encode(["image": image.base64EncodedString()])
    let task = Task {
        try await VisionParser().parse(body: body) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return ([], [])
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
