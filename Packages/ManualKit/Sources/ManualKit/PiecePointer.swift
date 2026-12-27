import CoreGraphics
import Foundation
import ImageIO

/// Answers which piece is at a point of a page, and what its outline is.
@MainActor
public final class PiecePointer {
    /// A piece under the pointer. Two hits are equal when they mean the same printed piece.
    public struct Hit: Hashable, Sendable {
        enum Place: Hashable, Sendable { case spot(Int), piece(drawing: Int, piece: Int) }
        public let page: Int
        let place: Place
        /// Elements this could be, best first.
        public let candidates: [Int]
        /// The first candidate is right beyond reasonable doubt.
        public let isCertain: Bool
        /// Shared by all pictures of the same physical piece; nil for parts boxes and the parts list.
        public let identity: Int?
        public let step: Int?
    }

    public let index: ManualIndex
    private var maps: [SIMD2<Int>: PieceMap] = [:]
    private var recent: [SIMD2<Int>] = []
    private var silhouettes: [Int: CGPath] = [:]

    public init(index: ManualIndex) { self.index = index }

    /// `point` is in page points with the origin at the bottom left. `slack` is how far off a thin piece may be hit, in points.
    public func hit(at point: CGPoint, page number: Int, slack: CGFloat = 1.5) -> Hit? {
        guard let page = index.pages[number] else { return nil }
        // Parts lie close together in their boxes; the nearest centre wins where margins overlap.
        let near = page.spots.indices.filter { page.spots[$0].rect.insetBy(dx: -2 * slack, dy: -2 * slack).contains(point) }
        if let i = near.min(by: { distance(point, page.spots[$0].rect) < distance(point, page.spots[$1].rect) }) {
            let s = page.spots[i]
            return Hit(page: number, place: .spot(i), candidates: [s.element], isCertain: true, identity: nil, step: s.step)
        }
        for (n, d) in page.drawings.enumerated().reversed() where d.rect.contains(point) {
            let map = map(number, n), px = CGFloat(d.width) / d.rect.width
            let x = Int((point.x - d.rect.minX) * px), y = Int((d.rect.maxY - point.y) * px)
            var best: (piece: Int, far: Int)?
            let reach = Int((slack * px).rounded())
            for yy in (y - reach)...(y + reach) { for xx in (x - reach)...(x + reach) {
                guard let p = map[xx, yy] else { continue }
                let far = (xx - x) * (xx - x) + (yy - y) * (yy - y)
                if far < best?.far ?? .max { best = (p, far) }
            } }
            if let best {
                let p = d.pieces[best.piece]
                return Hit(page: number, place: .piece(drawing: n, piece: best.piece), candidates: p.candidates, isCertain: p.isCertain, identity: p.identity, step: d.step)
            }
        }
        return nil
    }

    /// What a piece could be if it is none of its candidates: anything else in the parts box of its step, the same colour first.
    public func others(than hit: Hit) -> [ManualIndex.Element] {
        guard let step = hit.step else { return [] }
        let color = hit.candidates.first.map { index.elements[$0].color }
        let rest = index.elements.filter { !hit.candidates.contains($0.id) && $0.steps.contains(step) }
        // Small differences only come from the light, so they must not shuffle the list.
        func far(_ e: ManualIndex.Element) -> Int { color.map { $0.distance(to: e.color) / 40 } ?? 0 }
        return rest.sorted { (far($0), $0.id) < (far($1), $1.id) }
    }

    /// Outline in page points.
    public func outline(of hit: Hit) -> CGPath {
        guard let page = index.pages[hit.page] else { return CGMutablePath() }
        switch hit.place {
        case .spot(let i):
            let r = page.spots[i].rect
            return place(silhouette(of: page.spots[i].element), in: r)
        case .piece(let n, let piece):
            let d = page.drawings[n], map = map(hit.page, n)
            var x0 = d.width, y0 = d.height, x1 = -1, y1 = -1
            for y in 0..<d.height { for x in 0..<d.width where map.values[y * d.width + x] == piece { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            guard x1 >= x0 else { return CGMutablePath() }
            let shape = MaskOutline.path(width: x1 - x0 + 1, height: y1 - y0 + 1) { map.values[($1 + y0) * d.width + $0 + x0] == piece }
            let k = d.rect.width / CGFloat(d.width)
            var t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: d.rect.minX + CGFloat(x0) * k, ty: d.rect.maxY - CGFloat(y0) * k)
            return shape.copy(using: &t) ?? shape
        }
    }

    /// Outline of an element's picture inside the unit square, y down.
    public func silhouette(of element: Int) -> CGPath {
        if let known = silhouettes[element] { return known }
        var path: CGPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1, height: 1), cornerWidth: 0.05, cornerHeight: 0.05, transform: nil)
        if let source = CGImageSourceCreateWithData(index.elements[element].picture as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let w = image.width, h = image.height
            var alpha = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            if drawn {
                let shape = MaskOutline.path(width: w, height: h) { alpha[($1 * w + $0) * 4 + 3] > 127 }
                var t = CGAffineTransform(scaleX: 1 / CGFloat(w), y: 1 / CGFloat(h))
                path = shape.copy(using: &t) ?? path
            }
        }
        silhouettes[element] = path
        return path
    }

    // MARK: Details

    private func place(_ unit: CGPath, in r: CGRect) -> CGPath {
        var t = CGAffineTransform(a: r.width, b: 0, c: 0, d: -r.height, tx: r.minX, ty: r.maxY)
        return unit.copy(using: &t) ?? unit
    }

    private func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat { r.contains(p) ? 0 : max(max(r.minX - p.x, p.x - r.maxX), max(r.minY - p.y, p.y - r.maxY)) }

    private func map(_ page: Int, _ drawing: Int) -> PieceMap {
        let key = SIMD2(page, drawing)
        if let known = maps[key] { return known }
        let map = index.pages[page]!.drawings[drawing].pieceMap()
        maps[key] = map
        recent.append(key)
        // A few spreads' worth is plenty; unpacking again takes a millisecond.
        if recent.count > 24 { maps[recent.removeFirst()] = nil }
        return map
    }
}
