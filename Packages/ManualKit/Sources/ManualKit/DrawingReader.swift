import CoreGraphics
import Foundation

/// One assembly picture on a page, at the artwork's own pixels.
struct Drawing: Sendable {
    let page: Int
    let step: Int
    /// Visible area on the page, in points.
    let rect: CGRect
    let bitmap: Bitmap
    let background: RGB
    /// Page points per bitmap pixel.
    let pointsPerPixel: CGSize
    let order: Int
    /// Printed inside a white call-out box, which means a small sub-build.
    let isCallout: Bool
    /// Place within the step, from the small numbers; 99 when it shows the finished step.
    let part: Int
}

enum DrawingReader {
    /// Pictures on the page that are neither parts-box entries nor page furniture.
    static func read(page: ScannedPage, parts: [LabeledPart], steps: StepReader, furniture: Set<String>, source: ManualSource) -> [Drawing] {
        let paper = page.shapes.first { $0.kind == .fill && $0.bounds.width >= page.bounds.width * 0.98 && $0.bounds.height >= page.bounds.height * 0.98 }
        guard paper != nil, steps.buildPages?.contains(page.number) == true else { return [] }
        // Life-size templates are framed in green; they repeat the drawing next to them at another scale.
        let templates = page.shapes.filter { $0.kind == .stroke && $0.bounds.width > 120 && $0.isGreen && $0.elementCount <= 6 }.map(\.bounds)
        // The bottom margin holds the page number and the progress bar with its little figure.
        let margin = page.bounds.minY + page.bounds.height * 0.13
        let candidates = page.images.filter { image in
            guard image.isUpright, !furniture.contains(image.hash), image.clip.width > 10, image.clip.height > 10, image.clip.maxY > margin else { return false }
            let area = image.clip.width * image.clip.height
            guard !templates.contains(where: { $0.contains(CGPoint(x: image.clip.midX, y: image.clip.midY)) }) else { return false }
            return !parts.contains { part in
                let shared = part.rect.intersection(image.clip)
                return !shared.isNull && shared.width * shared.height > min(area, part.rect.width * part.rect.height) * 0.4
            }
        }.sorted { $0.clip.width * $0.clip.height > $1.clip.width * $1.clip.height }

        // Large drawings are sometimes patched with smaller tiles; the biggest tile sets the pixel grid.
        var kept: [PlacedImage] = []
        for image in candidates {
            let area = image.clip.width * image.clip.height
            let covered = kept.contains { let s = $0.clip.intersection(image.clip); return !s.isNull && s.width * s.height > area * 0.6 }
            if !covered { kept.append(image) }
        }
        // Some drawings are stored as neighbouring tiles that share an edge; put those back together.
        func callout(_ image: PlacedImage) -> CGRect? {
            page.shapes.filter { $0.kind == .fill && $0.isWhite && $0.order < image.order && $0.bounds.insetBy(dx: -2, dy: -2).contains(image.clip) }
                .map(\.bounds).min { $0.width * $0.height < $1.width * $1.height }
        }
        var tiles = kept.map { (image: $0, clip: $0.clip, box: callout($0)) }
        var joined = true
        while joined {
            joined = false
            search: for i in tiles.indices { for j in tiles.indices where j > i && tiles[i].box == tiles[j].box && (touch(tiles[i].clip, tiles[j].clip) || tiles[i].clip.contains(tiles[j].clip.insetBy(dx: 1, dy: 1))) {
                tiles[i].clip = tiles[i].clip.union(tiles[j].clip)
                tiles.remove(at: j)
                joined = true
                break search
            } }
        }
        return tiles.compactMap { image, clip, box in
            guard let (bitmap, rect) = source.aligned(page: page.number, to: image, clip: clip) else { return nil }
            guard steps.lifeSize[page.number]?.contains(where: rect.contains) != true else { return nil }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            return Drawing(page: page.number, step: steps.step(at: center, page: page.number), rect: rect, bitmap: bitmap, background: bitmap.borderColor,
                           pointsPerPixel: CGSize(width: rect.width / CGFloat(bitmap.width), height: rect.height / CGFloat(bitmap.height)),
                           order: image.order, isCallout: box != nil, part: steps.partialStep(of: rect, page: page.number))
        }.filter(isAssembly)
    }

    /// Whether two pictures share an edge the way tiles do: exactly side by side, over most of the shorter side.
    private static func touch(_ a: CGRect, _ b: CGRect) -> Bool {
        func shared(_ lo1: CGFloat, _ hi1: CGFloat, _ lo2: CGFloat, _ hi2: CGFloat) -> Bool { min(hi1, hi2) - max(lo1, lo2) > 0.7 * min(hi1 - lo1, hi2 - lo2) }
        let gapX = min(abs(a.maxX - b.minX), abs(b.maxX - a.minX)), gapY = min(abs(a.maxY - b.minY), abs(b.maxY - a.minY))
        return (gapX < 1.6 && shared(a.minY, a.maxY, b.minY, b.maxY)) || (gapY < 1.6 && shared(a.minX, a.maxX, b.minX, b.maxX))
    }

    /// Pictures that repeat through the manual: bag openings, rotate signs, info icons and the progress bar figure.
    static func furniture(_ pages: [ScannedPage]) -> Set<String> {
        var seen: [String: Set<Int>] = [:]
        for page in pages { for image in page.images { seen[image.hash, default: []].insert(page.number) } }
        return Set(seen.filter { $0.value.count >= 3 }.keys)
    }

    /// Previews of a finished sub-build are washed out, and icons or photos have no outline ink.
    private static func isAssembly(_ d: Drawing) -> Bool {
        var ink = 0, drawn = 0
        for p in d.bitmap.pixels where p.distance(to: d.background) > 30 { drawn += 1; if p.luma < 70 { ink += 1 } }
        return drawn > 60 && Double(ink) / Double(drawn) > 0.02
    }
}
