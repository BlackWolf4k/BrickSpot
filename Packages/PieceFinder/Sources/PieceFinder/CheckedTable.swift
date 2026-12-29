#if !RELEASE
import CoreGraphics
import CoreText
import Foundation
import simd

/// A table that the user has gone through and saved: where the parts lie that they looked at, and which lights were wrong. Nothing else says as
/// reliably what is right, so the search learns more from these tables than from anything else.
///
/// A table is kept as `<name>.json`, with its pictures `<name>_live.jpg` and, if there was one, `<name>_flash.jpg`.
public struct CheckedTable: Codable, Sendable, Equatable {
    public struct Mark: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            /// The user has confirmed the light.
            case right
            /// The search had not found the piece, and the user pointed it out.
            case missed
            /// The light was on something else.
            case wrong
            /// It was lit up when the table was saved, and the user had left it like that.
            case lit

            /// Whether the part lies there.
            public var isThere: Bool { self != .wrong }
        }

        public let kind: Kind
        /// Where the user pointed, or the middle of the light, in pixels of the pictures.
        public let x: Int, y: Int
        /// The outline as pairs of pixels; none if it could not be told.
        public let outline: [[Int]]
        /// Whether the search was sure of the light; nothing if there was none.
        public let wasSure: Bool?
    }

    public struct Piece: Codable, Sendable, Equatable {
        public let element: String, name: String
        public let marks: [Mark]

        public init(element: String, name: String, marks: [Mark]) { self.element = element; self.name = name; self.marks = marks }
    }

    /// When the live picture was taken.
    public let time: Date
    /// How the camera stood: distance in millimetres, and which way is up.
    public let camera: [Float]
    public let pieces: [Piece]
    /// Where the table had changed between the photo with flash and the live picture, as numbers of the cells of a `Glance`. The photo says nothing
    /// about these places. None at all if there is no such photo.
    public let changedSinceFlash: [Int]?

    public init(time: Date, camera: TableCamera, pieces: [Piece], changedSinceFlash: [Bool]?) {
        // The file only knows whole seconds.
        self.time = Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
        self.camera = [camera.distance, camera.up.x, camera.up.y, camera.up.z]
        self.pieces = pieces
        self.changedSinceFlash = changedSinceFlash.map { cells in cells.indices.filter { cells[$0] } }
    }

    // MARK: As a file

    public init(from data: Data) throws {
        let coder = JSONDecoder()
        coder.dateDecodingStrategy = .iso8601
        self = try coder.decode(CheckedTable.self, from: data)
    }

    public var data: Data? {
        let coder = JSONEncoder()
        coder.dateEncodingStrategy = .iso8601
        coder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? coder.encode(self)
    }
}

extension CheckedTable.Mark {
    init(_ kind: Kind, at p: SIMD2<Float>, outline: [SIMD2<Float>], wasSure: Bool?, in size: SIMD2<Float>) {
        func pixel(_ p: SIMD2<Float>) -> SIMD2<Int> { SIMD2(p * size, rounding: .toNearestOrAwayFromZero) }
        self.init(kind: kind, x: pixel(p).x, y: pixel(p).y, outline: outline.map { [pixel($0).x, pixel($0).y] }, wasSure: wasSure)
    }
}

// MARK: For people

extension CheckedTable {
    /// The live picture with all marks on it, to look through what was saved: what is there in blue if it was lit up, in green if it was missed, and
    /// lights on something else crossed out in red. What the user has said themselves has a thick line.
    public func drawn(on photo: Photo) -> CGImage? {
        guard let image = photo.image(), let c = CGContext(data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let h = CGFloat(photo.height)
        c.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(photo.width), height: h))
        c.setLineJoin(.round)

        func write(_ s: String, at p: CGPoint, size: CGFloat) {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
            let box = CTLineGetBoundsWithOptions(line, []).insetBy(dx: -size * 0.35, dy: -size * 0.15).offsetBy(dx: p.x, dy: p.y)
            c.setFillColor(CGColor(gray: 0, alpha: 0.72))
            c.addPath(CGPath(roundedRect: box, cornerWidth: size * 0.3, cornerHeight: size * 0.3, transform: nil))
            c.fillPath()
            c.textPosition = p
            CTLineDraw(line, c)
        }

        for (n, piece) in pieces.enumerated() {
            for m in piece.marks {
                let p = CGPoint(x: CGFloat(m.x), y: h - CGFloat(m.y)), color = m.kind.color, path = CGMutablePath()
                if m.outline.count > 2 {
                    path.addLines(between: m.outline.map { CGPoint(x: CGFloat($0[0]), y: h - CGFloat($0[1])) })
                    path.closeSubpath()
                } else { path.addEllipse(in: CGRect(x: p.x - 26, y: p.y - 26, width: 52, height: 52)) }
                let box = path.boundingBox
                if m.kind == .wrong {
                    path.move(to: CGPoint(x: box.minX, y: box.minY)); path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                    path.move(to: CGPoint(x: box.minX, y: box.maxY)); path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
                }
                let width: CGFloat = m.kind == .lit ? 3 : 6
                for (color, width) in [(CGColor(gray: 0, alpha: 0.6), width + 4), (color, width)] {
                    c.addPath(path)
                    c.setStrokeColor(color)
                    c.setLineWidth(width)
                    c.strokePath()
                }
                if pieces.count > 1 { write("\(n + 1)", at: CGPoint(x: box.maxX + 6, y: box.maxY - 8), size: 22) }
            }
        }
        for (n, piece) in pieces.enumerated() {
            let counts = CheckedTable.Mark.Kind.allCases.compactMap { k in let n = piece.marks.count { $0.kind == k }; return n > 0 ? "\(n) \(k.rawValue)" : nil }.joined(separator: ", ")
            write((pieces.count > 1 ? "\(n + 1)  " : "") + "\(piece.name) (\(piece.element)): \(counts)", at: CGPoint(x: 24, y: h - 44 - CGFloat(n) * 42), size: 26)
        }
        return c.makeImage()
    }
}

extension CheckedTable.Mark.Kind {
    fileprivate var color: CGColor {
        switch self {
        case .right, .lit: CGColor(srgbRed: 0, green: 0.71, blue: 1, alpha: 1)
        case .missed: CGColor(srgbRed: 0.2, green: 0.9, blue: 0.35, alpha: 1)
        case .wrong: CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1)
        }
    }
}
#endif
