import Foundation
import Testing
@testable import AppleNocaParserCore

@Test func topLeftCoordinates() throws {
    let box = Box(vision: CGRect(x: -0.01, y: 0.123456, width: 1.03, height: 0.25))
    let edges = try JSONDecoder().decode([Double].self, from: JSONEncoder().encode(box))
    #expect(edges == [0, 0.6265, 1, 0.8765])
}

private let size = ImageSize(width: 1280, height: 800)

@Test func intersectionAndSuppression() {
    let a = Box(0, 0, 0.6, 1)
    let b = Box(0.4, 0, 1, 1)
    #expect(abs(a.iou(b) - 0.2) < 0.00001)
    #expect(a.iou(a) == 1)
    #expect(a.iou(Box(0.7, 0, 1, 1)) == 0)
    func item(_ source: Source, _ confidence: Double) -> Element {
        Element(type: .text, bbox: a, interactivity: true, content: "Label",
                source: source, confidence: confidence)
    }
    let candidates = [item(.rect, 1), item(.ocr, 0.99), item(.fused, 0.2), item(.fused, 0.7)]
    let kept = Fusion.suppress(candidates)
    #expect(kept.count == 1)
    #expect(kept.first?.source == .fused)
    #expect(kept.first?.confidence == 0.7)
    #expect(Fusion.suppress(Array(candidates.prefix(2))).first?.source == .ocr)
}

@Test func readingOrderAndLimit() {
    let texts = [
        Observation(box: Box(0.1, 0.3, 0.3, 0.34), confidence: 1, text: "Bottom"),
        Observation(box: Box(0.7, 0.1, 0.8, 0.14), confidence: 1, text: "Right"),
        Observation(box: Box(0.1, 0.11, 0.3, 0.15), confidence: 1, text: "Left"),
    ]
    let sorted = Fusion.merge(texts: texts, rectangles: [], size: size, limit: 3)
    #expect(sorted.map(\.content) == ["Left", "Right", "Bottom"])
    #expect(sorted.map(\.id) == [0, 1, 2])
    let limited = Fusion.merge(texts: texts.reversed(), rectangles: [], size: size, limit: 2)
    #expect(limited.map(\.content) == ["Left", "Right"])
}

@Test func controlFusionAndFiltering() {
    let button = Box(0.1, 0.1, 0.29, 0.2)
    let controls = [
        button, Box(0.08, 0.08, 0.31, 0.22), Box(0, 0, 1, 1),
        Box(0.4, 0.1, 0.9, 0.2), Box(0.1, 0.4, 0.3, 0.5), Box(0.5, 0.4, 0.56, 0.5),
    ]
    let texts = [
        Observation(box: Box(0.2, 0.12, 0.27, 0.18), confidence: 1, text: "As"),
        Observation(box: Box(0.12, 0.12, 0.19, 0.18), confidence: 1, text: "Save"),
        Observation(box: Box(0.42, 0.12, 0.65, 0.18), confidence: 1, text: "Search…"),
        Observation(box: Box(0.4, 0.7, 0.6, 0.8), confidence: 0.987654, text: "Help"),
    ]
    let items = Fusion.merge(texts: texts, rectangles: controls.map { Observation(box: $0, confidence: 0.9) },
                             size: size, limit: 20)
    #expect(items.map(\.type) == [.button, .input, .input, .icon, .text])
    #expect(items.map(\.source) == [.fused, .fused, .rect, .rect, .ocr])
    #expect(items.first?.bbox == button)
    #expect(items.first?.content == "Save As")
    #expect(items.last?.confidence == 0.9877)
    #expect(items.allSatisfy { $0.interactivity })
}

@Test(arguments: [("Delete…", ElementType.button), ("Delete...", .button), ("Search…", .input)])
func ellipsisControls(label: String, expected: ElementType) {
    let text = Observation(box: Box(0.16, 0.12, 0.24, 0.18), confidence: 1, text: label)
    let rect = Observation(box: Box(0.1, 0.1, 0.3, 0.2), confidence: 1)
    let items = Fusion.merge(texts: [text], rectangles: [rect], size: size, limit: 1)
    #expect(items.first?.type == expected)
    let field = Observation(box: Box(0.15, 0.1, 0.65, 0.2), confidence: 1)
    #expect(Fusion.merge(texts: [text], rectangles: [field], size: size, limit: 1).first?.type == .input)
}

@Test func guardWithoutCandidates() async {
    var elements = [Element(type: .input, bbox: Box(0, 0, 1, 1), interactivity: true,
                            content: "Search…", source: .fused, confidence: 1)]
    let report = await FMGuard.assess(&elements)
    #expect(!report.used && report.status == "no_candidates")
    #expect(elements.first?.risk == nil)
}

@Test func guardKeepsHighestSeverity() {
    var elements = (0...2).map { Element(id: $0, type: .button, bbox: Box(0, 0, 1, 1),
        interactivity: true, content: "Action", source: .fused, confidence: 1) }
    let ids = FMGuard.apply([(1, "low", "initial"), (0, "high", "destructive"), (0, "medium", "later"),
                             (1, "medium", "purchase"), (1, "low", "later")], to: &elements)
    #expect(ids == [0, 1])
    #expect(elements.map(\.risk) == ["high", "medium", "none"])
    #expect(elements.map(\.riskReason) == ["destructive", "purchase", nil])
}
