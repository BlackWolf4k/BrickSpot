import CoreGraphics
import Foundation
import PDFKit

public enum ManualError: LocalizedError {
    case unreadable(URL)
    case locked(URL)
    case notAManual(URL)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url): return "“\(url.lastPathComponent)” could not be opened as a PDF."
        case .locked(let url): return "“\(url.lastPathComponent)” is password protected."
        case .notAManual(let url): return "“\(url.lastPathComponent)” does not look like a LEGO building manual: no numbered steps or parts list were found."
        }
    }
}

/// The PDF, opened twice: CoreGraphics for its drawing commands, PDFKit for its text.
public final class ManualSource: @unchecked Sendable {
    public let url: URL
    public let pageCount: Int
    private let drawing: CGPDFDocument
    private let text: PDFDocument
    private let textLock = NSLock()

    public init(url: URL) throws {
        guard let drawing = CGPDFDocument(url as CFURL), let text = PDFDocument(url: url), drawing.numberOfPages > 0 else {
            throw ManualError.unreadable(url)
        }
        guard drawing.isUnlocked else { throw ManualError.locked(url) }
        self.url = url
        self.drawing = drawing
        self.text = text
        pageCount = drawing.numberOfPages
    }

    /// Page numbers start at 1, as in the PDF.
    public func scan(page number: Int) -> ScannedPage? {
        drawing.page(at: number).map(PageScanner.scan)
    }

    public func raster(page number: Int, pixelsPerPoint: CGFloat, region: CGRect? = nil, smooth: Bool = false) -> PageRaster? {
        drawing.page(at: number).flatMap { PageRaster(page: $0, pixelsPerPoint: pixelsPerPoint, region: region, smooth: smooth) }
    }

    /// An area of the finished page on the pixel grid of one of its pictures, so nothing is resampled.
    func aligned(page number: Int, to image: PlacedImage, clip: CGRect? = nil) -> (bitmap: Bitmap, rect: CGRect)? {
        guard let page = drawing.page(at: number) else { return nil }
        let sx = CGFloat(image.pixelWidth) / image.rect.width, sy = CGFloat(image.pixelHeight) / image.rect.height
        let clip = (clip ?? image.clip).intersection(page.getBoxRect(.cropBox))
        guard !clip.isNull, clip.width > 0, clip.height > 0 else { return nil }
        let x0 = ((clip.minX - image.rect.minX) * sx).rounded(.down), x1 = ((clip.maxX - image.rect.minX) * sx).rounded(.up)
        let y0 = ((clip.minY - image.rect.minY) * sy).rounded(.down), y1 = ((clip.maxY - image.rect.minY) * sy).rounded(.up)
        let w = Int(x1 - x0), h = Int(y1 - y0)
        guard w > 0, h > 0, w * h < 50_000_000,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .none
        context.concatenate(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -image.rect.minX * sx - x0, ty: -image.rect.minY * sy - y0))
        context.drawPDFPage(page)
        let raw = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var bitmap = Bitmap(width: w, height: h, fill: RGB(255, 255, 255))
        for i in 0..<(w * h) { bitmap.pixels[i] = RGB(raw[i * 4], raw[i * 4 + 1], raw[i * 4 + 2]) }
        return (bitmap, CGRect(x: image.rect.minX + x0 / sx, y: image.rect.minY + y0 / sy, width: CGFloat(w) / sx, height: CGFloat(h) / sy))
    }

    public func tokens(onPage number: Int) -> [TextToken] {
        // PDFKit pages are not safe to read from several threads at once.
        textLock.withLock { text.page(at: number - 1).map(PageTextReader.tokens) ?? [] }
    }
}
