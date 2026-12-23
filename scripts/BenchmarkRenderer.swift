// Rasterize the benchmark's limited SVG vocabulary (rounded rectangles and text)
// without a display, web view, third-party fonts, or a browser installation.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

private func color(_ hex: String) -> CGColor {
    let rgb = UInt32(hex.dropFirst(), radix: 16)!
    func channel(_ shift: Int) -> CGFloat { CGFloat((rgb >> shift) & 255) / 255 }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}

final class Renderer: NSObject, XMLParserDelegate {
    private var context: CGContext!
    private var height: CGFloat = 0
    private var style: [String: String] = [:]
    private var label = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        func n(_ key: String) -> CGFloat { CGFloat(Double(a[key] ?? "0")!) }
        switch name {
        case "svg":
            let scale = n("width") / CGFloat(Double(a["viewBox"]!.split(separator: " ")[2])!)
            height = n("height") / scale
            context = CGContext(data: nil, width: Int(n("width")), height: Int(n("height")),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context.scaleBy(x: scale, y: scale)
        case "rect":
            let rect = CGRect(x: n("x"), y: height - n("y") - n("height"), width: n("width"), height: n("height"))
            context.saveGState()
            if a["filter"] != nil {
                context.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: CGColor(gray: 0, alpha: 0.18))
            }
            context.setFillColor(color(a["fill"]!))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: n("rx"), cornerHeight: n("rx"), transform: nil))
            if let stroke = a["stroke"] {
                context.setStrokeColor(color(stroke))
                context.drawPath(using: .fillStroke)
            } else {
                context.fillPath()
            }
            context.restoreGState()
        case "text":
            label = ""
            style = a
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { label += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "text" else { return }
        let bold = style["font-weight"] == "700"
        let family = style["font-family"]!.hasPrefix("Menlo") ? "Menlo" : "HelveticaNeue"
        let font = CTFontCreateWithName((family + (bold ? "-Bold" : "")) as CFString, Double(style["font-size"]!)!, nil)
        let text = NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(style["fill"]!),
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let anchor = style["text-anchor"]
        let offset = anchor == "middle" ? width / 2 : (anchor == "end" ? width : 0)
        context.textPosition = CGPoint(x: Double(style["x"]!)! - offset, y: height - Double(style["y"]!)!)
        CTLineDraw(line, context)
    }

    func save(_ url: URL) throws {
        guard let image = context.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let parser = XMLParser(data: try Data(contentsOf: url))
    let renderer = Renderer()
    parser.delegate = renderer
    guard parser.parse() else { throw parser.parserError ?? CocoaError(.fileReadCorruptFile) }
    try renderer.save(url.deletingPathExtension().appendingPathExtension("png"))
}
