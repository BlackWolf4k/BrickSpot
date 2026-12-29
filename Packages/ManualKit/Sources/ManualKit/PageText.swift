import CoreGraphics
import PDFKit

#if os(macOS)
private typealias Font = NSFont
#else
private typealias Font = UIFont
#endif

/// A run of characters printed together, such as "2x", "122" or "6024495".
public struct TextToken: Sendable, Equatable {
    public let text: String
    /// Page points, origin bottom-left.
    public let rect: CGRect
    public let fontSize: CGFloat

    /// The number in a quantity label such as "2x"; nil for any other text.
    public var quantity: Int? {
        guard text.count >= 2, let last = text.last, last == "x" || last == "×" else { return nil }
        return Int(text.dropLast())
    }

    public var integer: Int? { text.allSatisfy(\.isASCIIDigit) ? Int(text) : nil }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

enum PageTextReader {
    static func tokens(on page: PDFPage) -> [TextToken] {
        guard let attributed = page.attributedString, attributed.length > 0 else { return [] }
        let string = attributed.string as NSString
        var tokens: [TextToken] = []
        var text = ""
        var box = CGRect.null
        var size: CGFloat = 0
        var lastGlyph: CGRect?

        func flush() {
            if !text.isEmpty {
                let token = TextToken(text: singleCopy(of: text, width: box.width, fontSize: size), rect: box, fontSize: size)
                // The second copy of overprinted text can also turn up later on its own.
                let known = tokens.contains { $0.text == token.text && $0.rect.intersection(token.rect).width > token.rect.width * 0.6 && $0.rect.intersection(token.rect).height > token.rect.height * 0.6 }
                if !known { tokens.append(token) }
            }
            text = ""
            box = .null
            lastGlyph = nil
        }

        // `string` contains line breaks that PDFKit made up; `characterBounds` does not count them.
        var glyphIndex = -1
        for i in 0..<attributed.length {
            let glyph = string.substring(with: NSRange(location: i, length: 1))
            if glyph.rangeOfCharacter(from: .newlines) != nil { flush(); continue }
            glyphIndex += 1
            guard glyph.rangeOfCharacter(from: .whitespaces) == nil else { flush(); continue }
            let bounds = page.characterBounds(at: glyphIndex)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let glyphSize = (attributed.attribute(.font, at: i, effectiveRange: nil) as? Font)?.pointSize ?? bounds.height

            if let last = lastGlyph {
                let sameLine = abs(bounds.midY - last.midY) < glyphSize * 0.4
                let gap = bounds.minX - last.maxX
                if !sameLine || gap > glyphSize * 0.35 || gap < -glyphSize * 1.1 || abs(glyphSize - size) > 0.5 { flush() }
            }
            text += glyph
            box = box.union(bounds)
            size = glyphSize
            lastGlyph = bounds
        }
        flush()
        return tokens
    }

    /// Outlined and shadowed text is printed several times in the same spot, which reads as "317317" squeezed into the space of "317".
    static func singleCopy(of text: String, width: CGFloat, fontSize: CGFloat) -> String {
        let glyphs = Array(text)
        func expected(_ v: ArraySlice<Character>) -> CGFloat { v.reduce(0) { $0 + ($1 == "1" ? 0.3 : 0.5) * fontSize } }
        guard glyphs.count > 1, width < expected(glyphs[...]) * 0.75 else { return text }
        for length in 1...(glyphs.count / 2) where glyphs.count % length == 0 {
            if glyphs.indices.allSatisfy({ glyphs[$0] == glyphs[$0 % length] }), expected(glyphs[..<length]) < width * 1.7 { return String(glyphs[..<length]) }
        }
        return text
    }
}
