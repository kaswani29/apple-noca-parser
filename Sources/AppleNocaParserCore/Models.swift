import Foundation

public enum OCRLevel: String, Sendable { case accurate, fast }
public enum SoMFormat: String, Sendable { case png, jpeg }

public struct ParserConfiguration: Sendable {
    public var ocrLevel: OCRLevel = .accurate
    public var somFormat: SoMFormat = .png
    public var maxElements = 128
    public var enableFMGuard = false

    public init() {}
}

struct ParseRequest: Decodable {
    let image: String
    let includeSom: Bool?

    enum CodingKeys: String, CodingKey {
        case image
        case includeSom = "include_som"
    }
}

struct ImageSize: Encodable, Sendable {
    let width: Int
    let height: Int
}

enum ElementType: String, Encodable, Sendable { case text, button, icon, input }
enum Source: String, Encodable, Sendable {
    case ocr = "apple_vision_ocr"
    case rect = "apple_vision_rect"
    case fused = "apple_vision_fused"

    var priority: Int {
        switch self {
        case .rect: 0
        case .ocr: 1
        case .fused: 2
        }
    }
}

struct Element: Encodable, Sendable {
    var id = 0
    let type: ElementType
    let bbox: Box
    let interactivity: Bool
    let content: String
    let source: Source
    let confidence: Double
    var risk: String?
    var riskReason: String?
}

struct GuardReport: Encodable, Sendable {
    let enabled: Bool
    var available = false
    var used = false
    var status: String
    var flaggedIds: [Int] = []
}

struct Timings: Encodable {
    var decodeMs = 0.0
    var visionMs = 0.0
    var mergeMs = 0.0
    var somMs = 0.0
    var fmGuardMs = 0.0
    var totalMs = 0.0
}

struct ParseResponse: Encodable {
    struct OmniParser: Encodable {
        let parsedContentList: [Element]
        let imageSize: ImageSize
    }

    let omniParser: OmniParser
    let parsedContentList: [Element]
    let somImageBase64: String?
    let somMediaType: String
    let latency: Double
    let parseMs: Double
    let elementCount: Int
    let timingsMs: Timings
    let engine = "apple-vision-ane"
    let fmGuard: GuardReport
}

enum ParserError: Error {
    case invalidImage, imageTooLarge, renderingFailed
}
