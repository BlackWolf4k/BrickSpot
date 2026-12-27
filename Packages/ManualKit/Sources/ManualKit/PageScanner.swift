import CoreGraphics
import CryptoKit
import Foundation

/// A bitmap placed on a manual page. LEGO manuals draw every part and every assembly as one of these.
public struct PlacedImage: Sendable {
    /// Fingerprint of the image data, used to spot artwork that repeats on many pages.
    public let hash: String
    /// Size of the bitmap itself, in pixels.
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Where the full bitmap lands, in page points (origin bottom-left).
    public let rect: CGRect
    /// The part of `rect` that is actually visible.
    public let clip: CGRect
    /// False when the bitmap is rotated or skewed on the page.
    public let isUpright: Bool
    /// Paint order on the page; higher is on top.
    public let order: Int

    public var pixelsPerPoint: CGFloat { CGFloat(pixelWidth) / rect.width }
}

/// A straight-edged vector shape painted on the page (box frames, separators, backgrounds).
public struct PaintedShape: Sendable {
    public enum Kind: Sendable { case fill, stroke }
    public let kind: Kind
    public let bounds: CGRect
    /// Device colour components as written in the file (1, 3 or 4 values).
    public let color: [CGFloat]
    public let elementCount: Int
    public let order: Int

    public var isWhite: Bool {
        switch color.count {
        case 1, 3: return color.allSatisfy { $0 > 0.98 }
        case 4: return color.allSatisfy { $0 < 0.02 }
        default: return false
        }
    }

    /// Clearly green, like the frames around life-size templates.
    var isGreen: Bool {
        switch color.count {
        case 3: return color[1] > color[0] + 0.2 && color[1] > color[2] + 0.1
        case 4: return color[0] > 0.6 && color[2] > 0.6 && color[1] < 0.5
        default: return false
        }
    }
}

public struct ScannedPage: Sendable {
    public let number: Int
    public let bounds: CGRect
    public let images: [PlacedImage]
    public let shapes: [PaintedShape]
}

/// Walks a page's drawing commands and reports what is painted where.
enum PageScanner {
    static func scan(_ page: CGPDFPage) -> ScannedPage {
        let bounds = page.getBoxRect(.cropBox)
        let walker = Walker(bounds: bounds)
        let stream = CGPDFContentStreamCreateWithPage(page)
        let info = Unmanaged.passUnretained(walker).toOpaque()
        let scanner = CGPDFScannerCreate(stream, operatorTable, info)
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        return ScannedPage(number: page.pageNumber, bounds: bounds, images: walker.images, shapes: walker.shapes)
    }

    private struct GraphicsState {
        var ctm = CGAffineTransform.identity
        var fill: [CGFloat] = [0]
        var stroke: [CGFloat] = [0]
        var clip: CGRect
    }

    private final class Walker {
        var state: GraphicsState
        var stack: [GraphicsState] = []
        var path = CGMutablePath()
        var clipPending = false
        var images: [PlacedImage] = []
        var shapes: [PaintedShape] = []
        var order = 0
        var formDepth = 0

        init(bounds: CGRect) { state = GraphicsState(clip: bounds) }

        func endPath() {
            if clipPending {
                state.clip = state.clip.intersection(path.isEmpty ? .null : path.boundingBoxOfPath)
                clipPending = false
            }
            path = CGMutablePath()
        }

        func paint(fill: Bool, stroke: Bool) {
            if !path.isEmpty {
                var count = 0
                path.applyWithBlock { _ in count += 1 }
                let box = path.boundingBoxOfPath
                if fill { shapes.append(PaintedShape(kind: .fill, bounds: box, color: state.fill, elementCount: count, order: order)) }
                if stroke { shapes.append(PaintedShape(kind: .stroke, bounds: box, color: state.stroke, elementCount: count, order: order)) }
                order += 1
            }
            endPath()
        }
    }

    private static func walker(_ info: UnsafeMutableRawPointer?) -> Walker {
        Unmanaged<Walker>.fromOpaque(info!).takeUnretainedValue()
    }

    private static func number(_ s: CGPDFScannerRef) -> CGFloat {
        var v: CGPDFReal = 0
        CGPDFScannerPopNumber(s, &v)
        return v
    }

    private static func components(_ s: CGPDFScannerRef) -> [CGFloat] {
        var out: [CGFloat] = []
        var v: CGPDFReal = 0
        while CGPDFScannerPopNumber(s, &v) { out.append(v) }
        return out.reversed()
    }

    // The table is immutable once built, so sharing it between threads is safe.
    nonisolated(unsafe) private static let operatorTable: CGPDFOperatorTableRef = {
        let t = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(t, "q") { _, i in let w = walker(i); w.stack.append(w.state) }
        CGPDFOperatorTableSetCallback(t, "Q") { _, i in let w = walker(i); if let s = w.stack.popLast() { w.state = s } }
        CGPDFOperatorTableSetCallback(t, "cm") { s, i in
            let w = walker(i)
            let f = number(s), e = number(s), d = number(s), c = number(s), b = number(s), a = number(s)
            w.state.ctm = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f).concatenating(w.state.ctm)
        }
        CGPDFOperatorTableSetCallback(t, "m") { s, i in
            let w = walker(i); let y = number(s), x = number(s)
            w.path.move(to: CGPoint(x: x, y: y), transform: w.state.ctm)
        }
        CGPDFOperatorTableSetCallback(t, "l") { s, i in
            let w = walker(i); let y = number(s), x = number(s)
            if !w.path.isEmpty { w.path.addLine(to: CGPoint(x: x, y: y), transform: w.state.ctm) }
        }
        CGPDFOperatorTableSetCallback(t, "c") { s, i in
            let w = walker(i)
            let y3 = number(s), x3 = number(s), y2 = number(s), x2 = number(s), y1 = number(s), x1 = number(s)
            if !w.path.isEmpty {
                w.path.addCurve(to: CGPoint(x: x3, y: y3), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2), transform: w.state.ctm)
            }
        }
        for name in ["v", "y"] {
            CGPDFOperatorTableSetCallback(t, name) { s, i in
                let w = walker(i); let y3 = number(s), x3 = number(s), y1 = number(s), x1 = number(s)
                if !w.path.isEmpty { w.path.addQuadCurve(to: CGPoint(x: x3, y: y3), control: CGPoint(x: x1, y: y1), transform: w.state.ctm) }
            }
        }
        CGPDFOperatorTableSetCallback(t, "h") { _, i in let w = walker(i); if !w.path.isEmpty { w.path.closeSubpath() } }
        CGPDFOperatorTableSetCallback(t, "re") { s, i in
            let w = walker(i); let h = number(s), wd = number(s), y = number(s), x = number(s)
            w.path.addRect(CGRect(x: x, y: y, width: wd, height: h), transform: w.state.ctm)
        }
        for name in ["W", "W*"] { CGPDFOperatorTableSetCallback(t, name) { _, i in walker(i).clipPending = true } }
        CGPDFOperatorTableSetCallback(t, "n") { _, i in walker(i).endPath() }
        for name in ["f", "F", "f*"] { CGPDFOperatorTableSetCallback(t, name) { _, i in walker(i).paint(fill: true, stroke: false) } }
        for name in ["S", "s"] { CGPDFOperatorTableSetCallback(t, name) { _, i in walker(i).paint(fill: false, stroke: true) } }
        for name in ["B", "B*", "b", "b*"] { CGPDFOperatorTableSetCallback(t, name) { _, i in walker(i).paint(fill: true, stroke: true) } }
        for name in ["g", "rg", "k", "sc", "scn"] { CGPDFOperatorTableSetCallback(t, name) { s, i in walker(i).state.fill = components(s) } }
        for name in ["G", "RG", "K", "SC", "SCN"] { CGPDFOperatorTableSetCallback(t, name) { s, i in walker(i).state.stroke = components(s) } }
        CGPDFOperatorTableSetCallback(t, "Do") { s, i in drawObject(s, walker(i)) }
        return t
    }()

    /// Size and fingerprint of an image stream; masks do not count as pictures.
    private static func fingerprint(_ stream: CGPDFStreamRef) -> (width: Int, height: Int, hash: String)? {
        guard let dict = CGPDFStreamGetDictionary(stream) else { return nil }
        var width = 0, height = 0
        guard CGPDFDictionaryGetInteger(dict, "Width", &width), CGPDFDictionaryGetInteger(dict, "Height", &height), width > 0, height > 0 else { return nil }
        var isMask: CGPDFBoolean = 0
        if CGPDFDictionaryGetBoolean(dict, "ImageMask", &isMask), isMask != 0 { return nil }
        return autoreleasepool {
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(stream, &format) else { return nil }
            return (width, height, Insecure.MD5.hash(data: data as Data).prefix(8).map { String(format: "%02x", $0) }.joined())
        }
    }

    private static func drawObject(_ s: CGPDFScannerRef, _ w: Walker) {
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(s, &name), let name else { return }
        let content = CGPDFScannerGetContentStream(s)
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name) else { return }
        var streamRef: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &streamRef), let stream = streamRef,
              let dict = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype else { return }

        switch String(cString: subtype) {
        case "Image":
            guard let picture = fingerprint(stream) else { return }
            let ctm = w.state.ctm
            let rect = CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm)
            w.images.append(PlacedImage(
                hash: picture.hash, pixelWidth: picture.width, pixelHeight: picture.height, rect: rect, clip: rect.intersection(w.state.clip),
                isUpright: abs(ctm.b) < 0.001 && abs(ctm.c) < 0.001 && ctm.a > 0 && ctm.d > 0, order: w.order))
            w.order += 1
        case "Form" where w.formDepth < 8:
            var resources: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources else { return }
            let saved = w.state
            var matrix: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "Matrix", &matrix), let matrix, CGPDFArrayGetCount(matrix) == 6 {
                var v = [CGPDFReal](repeating: 0, count: 6)
                for k in 0..<6 { CGPDFArrayGetNumber(matrix, k, &v[k]) }
                w.state.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(w.state.ctm)
            }
            w.formDepth += 1
            let inner = CGPDFContentStreamCreateWithStream(stream, resources, content)
            let scanner = CGPDFScannerCreate(inner, operatorTable, Unmanaged.passUnretained(w).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            CGPDFContentStreamRelease(inner)
            w.formDepth -= 1
            w.state = saved
        default: break
        }
    }
}
