import CoreGraphics
import Foundation

extension Double {
    var rounded4: Double { (self * 10_000).rounded() / 10_000 }
}

/// Normalized, top-left coordinates. Keep full precision until wire encoding.
struct Box: Encodable, Sendable, Equatable {
    let x1, y1, x2, y2: Double

    init(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        func unit(_ n: Double) -> Double { min(1, max(0, n)) }
        x1 = unit(left)
        y1 = unit(top)
        x2 = unit(right)
        y2 = unit(bottom)
    }

    init(vision rect: CGRect) {
        self.init(rect.minX, 1 - rect.maxY, rect.maxX, 1 - rect.minY)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        for edge in [x1, y1, x2, y2] { try values.encode(edge.rounded4) }
    }

    var width: Double { max(0, x2 - x1) }
    var height: Double { max(0, y2 - y1) }
    var area: Double { width * height }
    var centerY: Double { (y1 + y2) / 2 }

    func intersection(_ other: Box) -> Double {
        let w = max(0, min(x2, other.x2) - max(x1, other.x1))
        let h = max(0, min(y2, other.y2) - max(y1, other.y1))
        return w * h
    }

    func iou(_ other: Box) -> Double {
        let overlap = intersection(other)
        let union = area + other.area - overlap
        return union > 0 ? overlap / union : 0
    }

    func containsText(_ text: Box) -> Bool {
        text.area > 0 && intersection(text) >= 0.70 * text.area
    }
}

struct Observation: Sendable {
    let box: Box
    let confidence: Double
    var text = ""
}

enum Fusion {
    // A fixed anchor per row avoids a non-transitive tolerance-based sort.
    static func readingOrder<T>(_ items: [T], box: (T) -> Box) -> [T] {
        let sorted = items.sorted { box($0).centerY < box($1).centerY }
        var ordered: [T] = []
        var start = 0
        while start < sorted.count {
            let anchor = box(sorted[start])
            let tolerance = min(0.02, max(0.004, anchor.height * 0.45))
            var end = start + 1
            while end < sorted.count && box(sorted[end]).centerY <= anchor.centerY + tolerance {
                end += 1
            }
            ordered += sorted[start..<end].sorted {
                let a = box($0), b = box($1)
                return (a.x1, a.y1, a.x2, a.y2) < (b.x1, b.y1, b.x2, b.y2)
            }
            start = end
        }
        return ordered
    }

    static func suppress(_ items: [Element]) -> [Element] {
        let ranked = items.sorted {
            ($0.source.priority, $0.confidence) > ($1.source.priority, $1.confidence)
        }
        var kept: [Element] = []
        for item in ranked where !kept.contains(where: { $0.bbox.iou(item.bbox) >= 0.55 }) {
            kept.append(item)
        }
        return kept
    }

    static func merge(texts: [Observation], rectangles: [Observation],
                      size: ImageSize, limit: Int) -> [Element] {
        let rects = rectangles.filter {
            let b = $0.box
            return b.area > 0 && b.area <= 0.45 && !(b.width > 0.92 && b.height > 0.5)
        }.sorted {
            // Assign a label once, to its tightest enclosing control.
            ($0.box.area, -$0.confidence) < ($1.box.area, -$1.confidence)
        }
        func aspect(_ b: Box) -> Double {
            b.width * Double(size.width) / (b.height * Double(size.height))
        }

        var groups = Array(repeating: [Observation](), count: rects.count)
        var elements: [Element] = []
        for text in texts where text.box.area > 0 && !text.text.isEmpty {
            if let index = rects.firstIndex(where: {
                $0.box.area <= 0.10 && $0.box.height <= 0.22 && $0.box.width <= 0.70 && $0.box.containsText(text.box)
            }) {
                groups[index].append(text)
            } else {
                let short = text.text.count <= 40 && text.text.split(separator: " ").count <= 6
                elements.append(Element(type: .text, bbox: text.box, interactivity: short,
                                        content: text.text, source: .ocr, confidence: text.confidence.rounded4))
            }
        }

        for (index, rect) in rects.enumerated() where !groups[index].isEmpty {
            let labels = readingOrder(groups[index], box: \.box)
            let content = labels.map(\.text).joined(separator: " ")
            let lower = content.lowercased()
            let placeholder = ["search", "enter ", "type ", "email", "password", "filter "]
                .contains { lower.hasPrefix($0) } || lower.hasSuffix("…") || lower.hasSuffix("...")
            let sparse = labels.reduce(0.0) { $0 + $1.box.width } < rect.box.width * 0.45
            let input = placeholder || (aspect(rect.box) >= 3 && sparse && labels[0].box.x1 < rect.box.x1 + 0.2 * rect.box.width)
            let score = (rect.confidence + labels.map(\.confidence).reduce(0, +) / Double(labels.count)) / 2
            elements.append(Element(type: input ? .input : .button, bbox: rect.box, interactivity: true,
                                    content: content, source: .fused, confidence: score.rounded4))
        }

        let unlabeled = rects.indices.filter { groups[$0].isEmpty }.sorted {
            rects[$0].confidence > rects[$1].confidence
        }
        for index in unlabeled {
            let rect = rects[index]
            guard !texts.contains(where: { rect.box.containsText($0.box) }),
                  !elements.contains(where: { $0.bbox.iou(rect.box) >= 0.35 }) else { continue }
            let wide = aspect(rect.box) >= 3
            elements.append(Element(type: wide ? .input : .icon, bbox: rect.box, interactivity: true,
                                    content: wide ? "Empty input field" : "Unlabeled icon",
                                    source: .rect, confidence: rect.confidence.rounded4))
        }

        var ordered = Array(readingOrder(suppress(elements), box: \.bbox).prefix(max(0, limit)))
        for i in ordered.indices { ordered[i].id = i }
        return ordered
    }
}
