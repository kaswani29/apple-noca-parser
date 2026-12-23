import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SoMRenderer {
    private static func color(_ element: Element) -> CGColor {
        if element.risk == "high" { return CGColor(srgbRed: 0.85, green: 0.04, blue: 0.10, alpha: 1) }
        switch element.type {
        case .button: return CGColor(srgbRed: 0.04, green: 0.34, blue: 0.88, alpha: 1)
        case .text: return CGColor(srgbRed: 0.01, green: 0.49, blue: 0.24, alpha: 1)
        case .icon, .input: return CGColor(srgbRed: 0.80, green: 0.31, blue: 0.00, alpha: 1)
        }
    }

    static func render(_ image: CGImage, elements: [Element], format: SoMFormat) throws -> Data {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmap)
        else { throw ParserError.renderingFailed }
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        if image.alphaInfo != .none {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(frame)
        }
        context.draw(image, in: frame)
        context.setLineWidth(2)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
        let style: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        // Keep Core Graphics' native y-up space so glyphs stay upright.
        for element in elements {
            let b = element.bbox
            let rect = CGRect(x: (b.x1 * w).rounded(), y: ((1 - b.y2) * h).rounded(),
                              width: (b.width * w).rounded(), height: (b.height * h).rounded())
            context.setStrokeColor(color(element))
            context.stroke(rect.insetBy(dx: 1, dy: 1))
        }
        for element in elements {
            let label = NSAttributedString(string: String(element.id), attributes: style)
            let line = CTLineCreateWithAttributedString(label)
            let textWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
            let width = min(w, max(18, ceil(textWidth) + 8)), height = min(h, 16)
            let x = min(w - width, max(0, (element.bbox.x1 * w).rounded()))
            let boxTopY = ((1 - element.bbox.y1) * h).rounded()
            // Place badge just above the box when space allows so label text stays readable.
            let y = boxTopY + height <= h ? boxTopY : max(0, boxTopY - height)
            let badge = CGRect(x: x, y: y, width: width, height: height)
            guard badge.width > 0, badge.height > 0 else { continue }
            context.setFillColor(color(element))
            context.addPath(CGPath(roundedRect: badge, cornerWidth: min(6, badge.width / 2),
                                   cornerHeight: min(6, badge.height / 2), transform: nil))
            context.fillPath()
            context.textPosition = CGPoint(x: (badge.midX - textWidth / 2).rounded(), y: badge.midY - 4)
            CTLineDraw(line, context)
        }
        guard let output = context.makeImage() else { throw ParserError.renderingFailed }
        let data = NSMutableData()
        let type = format == .png ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw ParserError.renderingFailed }
        let options: [CFString: Any]
        switch format {
        case .jpeg:
            options = [kCGImageDestinationLossyCompressionQuality: 0.85]
        case .png:
            options = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]]
        }
        CGImageDestinationAddImage(destination, output, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ParserError.renderingFailed }
        return data as Data
    }
}
