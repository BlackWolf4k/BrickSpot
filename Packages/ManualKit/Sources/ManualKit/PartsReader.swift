import CoreGraphics
import Foundation

/// A part picture on a page together with the "2x" printed under it.
struct LabeledPart: Sendable {
    let page: Int
    let quantity: Int
    /// Printed element number; only the inventory at the back of the manual has one.
    let elementID: String?
    let picture: PartPicture
    /// Where the part is drawn, in page points.
    let rect: CGRect
    let labelRect: CGRect
}

/// Cuts the parts out of parts boxes and inventory pages.
///
/// Pictures are often split into overlapping tiles inside the PDF, so this looks at the finished page rather than at the tiles.
enum PartsReader {
    /// Twice the artwork's 150 dpi, so no drawn pixel gets lost to rounding.
    static let pixelsPerPoint: CGFloat = 300 / 72

    static func read(page: ScannedPage, tokens: [TextToken], source: ManualSource) -> [LabeledPart] {
        let labels = tokens.filter { ($0.quantity ?? 0) > 0 && hasPicture(above: $0, on: page) }
        guard !labels.isEmpty else { return [] }
        // Only the area the labelled pictures can occupy: up and to the right of the labels.
        let box = labels.reduce(CGRect.null) { $0.union($1.rect) }
        let area = CGRect(x: box.minX - 8, y: box.minY - 2, width: box.width + 210, height: box.height + 150)
        guard let raster = source.raster(page: page.number, pixelsPerPoint: pixelsPerPoint, region: area, smooth: true) else { return [] }
        let numbers = tokens.filter { $0.integer != nil && (5...9).contains($0.text.count) }
        let blobs = Blobs(raster: raster, page: page, tokens: tokens)

        return labels.compactMap { label in
            guard let quantity = label.quantity, let picture = blobs.picture(above: label.rect, slack: label.fontSize) else { return nil }
            let number = numbers.first {
                abs($0.rect.minX - label.rect.minX) < label.fontSize * 0.4
                    && $0.rect.maxY < label.rect.minY && label.rect.minY - $0.rect.maxY < label.fontSize * 1.2
            }
            return LabeledPart(page: page.number, quantity: quantity, elementID: number?.text, picture: picture,
                               rect: raster.points(picture.bounds), labelRect: label.rect)
        }
    }

    /// Quantity labels sit left-aligned right under their picture; multipliers such as a big "2x" for a whole sub-build do not.
    private static func hasPicture(above label: TextToken, on page: ScannedPage) -> Bool {
        page.images.contains { image in
            let gap = image.clip.minY - label.rect.maxY
            return abs(image.clip.minX - label.rect.minX) < label.fontSize * 0.45 && gap > -1 && gap < label.fontSize * 0.9
        }
    }

    /// Connected drawings on the plain page background.
    private struct Blobs {
        let raster: PageRaster
        let background: RGB
        var labels: [Int32]
        var boxes: [PixelRect] = []
        var areas: [Int] = []

        init(raster: PageRaster, page: ScannedPage, tokens: [TextToken]) {
            self.raster = raster
            let bitmap = raster.bitmap, w = bitmap.width, h = bitmap.height
            var histogram: [RGB: Int] = [:]
            for i in stride(from: 0, to: w * h, by: 7) { histogram[bitmap.pixels[i], default: 0] += 1 }
            let bg = histogram.max { $0.value < $1.value }!.key
            background = bg
            var solid = [Bool](repeating: false, count: w * h)
            bitmap.pixels.withUnsafeBufferPointer { px in for i in 0..<(w * h) { solid[i] = px[i].distance(to: bg) > 26 } }

            // Box frames and printed text would otherwise glue parts together.
            func clear(_ r: CGRect, margin: Int) {
                let p = raster.pixels(r)
                for y in max(0, p.y - margin)..<min(h, p.maxY + margin) { for x in max(0, p.x - margin)..<min(w, p.maxX + margin) { solid[y * w + x] = false } }
            }
            for shape in page.shapes where shape.isWhite && shape.bounds.width > 20 && shape.bounds.height > 20 && (shape.kind == .stroke || shape.elementCount > 8) {
                let b = shape.bounds
                clear(CGRect(x: b.minX, y: b.minY, width: b.width, height: 0.5), margin: 3)
                clear(CGRect(x: b.minX, y: b.maxY - 0.5, width: b.width, height: 0.5), margin: 3)
                clear(CGRect(x: b.minX, y: b.minY, width: 0.5, height: b.height), margin: 3)
                clear(CGRect(x: b.maxX - 0.5, y: b.minY, width: 0.5, height: b.height), margin: 3)
            }
            for token in tokens { clear(token.rect, margin: 1) }

            labels = [Int32](repeating: 0, count: w * h)
            var stack: [Int] = []
            for seed in 0..<(w * h) where solid[seed] && labels[seed] == 0 {
                let id = Int32(boxes.count + 1)
                labels[seed] = id
                stack.append(seed)
                var minX = w, minY = h, maxX = 0, maxY = 0, area = 0
                while let i = stack.popLast() {
                    let x = i % w, y = i / w
                    area += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    for dy in -1...1 { for dx in -1...1 {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                        let j = yy * w + xx
                        if solid[j], labels[j] == 0 { labels[j] = id; stack.append(j) }
                    } }
                }
                boxes.append(PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
                areas.append(area)
            }
        }

        func picture(above label: CGRect, slack: CGFloat) -> PartPicture? {
            let anchor = raster.pixel(CGPoint(x: label.minX, y: label.maxY))
            let reach = Double(slack * raster.pixelsPerPoint)
            var best: (index: Int, area: Int)?
            for i in boxes.indices where areas[i] >= 12 {
                let box = boxes[i]
                let gap = Double(anchor.y) - Double(box.maxY)
                guard abs(Double(box.x) - Double(anchor.x)) < reach * 0.5, gap > -reach * 0.2, gap < reach * 0.9 else { continue }
                if best == nil || areas[i] > best!.area { best = (i, areas[i]) }
            }
            guard let best else { return nil }
            let r = boxes[best.index], id = Int32(best.index + 1), w = raster.bitmap.width
            var mask = [Bool](repeating: false, count: r.area)
            for y in 0..<r.height { for x in 0..<r.width { mask[y * r.width + x] = labels[(r.y + y) * w + r.x + x] == id } }
            return PartPicture(bitmap: raster.bitmap.cropped(to: r), mask: mask, bounds: r, background: background)
        }
    }
}
