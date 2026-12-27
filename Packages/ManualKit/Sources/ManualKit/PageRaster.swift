import CoreGraphics
import Foundation

/// A page painted at the artwork's own resolution, so its pixels are the original drawing pixels.
public struct PageRaster: Sendable {
    public let bitmap: Bitmap
    /// Page area covered, in points.
    public let bounds: CGRect
    public let pixelsPerPoint: CGFloat

    init?(page: CGPDFPage, pixelsPerPoint scale: CGFloat, region: CGRect? = nil, smooth: Bool = false) {
        let whole = page.getBoxRect(.cropBox)
        var bounds = whole
        if let region {
            // Snap to the page's pixel grid so a region holds exactly the pixels a full page would.
            let r = region.intersection(whole)
            guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
            let x0 = whole.minX + ((r.minX - whole.minX) * scale).rounded(.down) / scale, x1 = whole.minX + ((r.maxX - whole.minX) * scale).rounded(.up) / scale
            let y1 = whole.maxY - ((whole.maxY - r.maxY) * scale).rounded(.down) / scale, y0 = whole.maxY - ((whole.maxY - r.minY) * scale).rounded(.up) / scale
            bounds = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        let w = Int((bounds.width * scale - 0.01).rounded(.up)), h = Int((bounds.height * scale - 0.01).rounded(.up))
        guard w > 0, h > 0, w * h < 100_000_000,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = smooth ? .high : .none
        // Keep the top edge on a pixel boundary; rows are counted from the top.
        context.translateBy(x: 0, y: CGFloat(h) - bounds.height * scale)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.drawPDFPage(page)
        let raw = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var bitmap = Bitmap(width: w, height: h, fill: RGB(255, 255, 255))
        for i in 0..<(w * h) { bitmap.pixels[i] = RGB(raw[i * 4], raw[i * 4 + 1], raw[i * 4 + 2]) }
        self.bitmap = bitmap
        self.bounds = bounds
        self.pixelsPerPoint = scale
    }

    /// Page points to pixels (row 0 at the top).
    func pixel(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - bounds.minX) * pixelsPerPoint, y: (bounds.maxY - p.y) * pixelsPerPoint)
    }

    func pixels(_ r: CGRect) -> PixelRect {
        let a = pixel(CGPoint(x: r.minX, y: r.maxY)), b = pixel(CGPoint(x: r.maxX, y: r.minY))
        let x0 = max(0, min(bitmap.width, Int(a.x.rounded()))), y0 = max(0, min(bitmap.height, Int(a.y.rounded())))
        let x1 = max(x0, min(bitmap.width, Int(b.x.rounded()))), y1 = max(y0, min(bitmap.height, Int(b.y.rounded())))
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    func points(_ r: PixelRect) -> CGRect {
        CGRect(x: bounds.minX + CGFloat(r.x) / pixelsPerPoint, y: bounds.maxY - CGFloat(r.maxY) / pixelsPerPoint,
               width: CGFloat(r.width) / pixelsPerPoint, height: CGFloat(r.height) / pixelsPerPoint)
    }
}
