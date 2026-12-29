#if !RELEASE
import simd

/// A piece that has disappeared from where it was lit up. Whoever needs it takes it away; but somebody may also just have looked at it and put it
/// back, or pushed it aside while sorting the pile.
public struct Taking: Sendable {
    public enum Verdict: Sendable, Equatable {
        /// It has left the table.
        case gone
        /// It lies on the table again, where it was or somewhere else.
        case back
        /// Something has come to the table that may be it.
        case unclear
    }

    public let part: Int, place: Place
    /// The table before that, and where other pieces like it were.
    private let before: Glance, look: Look, others: [SIMD2<Float>]

    /// `places` are all where the part was known to lie, and `look` is one in room light.
    public init(of part: Int, from place: Place, places: [Place], before: Glance, look: Look) {
        self.part = part; self.place = place; self.before = before; self.look = look
        others = places.filter { !$0.isSame(as: place) }.map(\.middle)
    }

    /// What has become of it, with the `places` where the part lies as far as is known, now that the table looks like this.
    public func verdict(places: [Place], now: Glance, look: Look) -> Verdict {
        let changes = now.changes(since: before)
        if !changes.isOther(within: place.outline) { return .back }
        // Others like it do not count, not even if they were pushed a little.
        let new = places.filter { p in changes.isOther(within: p.outline) && !others.contains { simd_distance($0, p.middle) < 0.03 } }
        if new.contains(where: \.isSure) { return .back }
        let scene = self.look.scene, size = scene.camera.center * 2, outline = place.outline.map { scene.turnedPoint($0 * size) }
        // Light pieces hardly stand out from a white table.
        let contrast = max(0.05, min(0.2, 0.4 * scene.contrast(within: outline)))
        return new.isEmpty && !look.scene.hasMore(than: scene, by: abs(Contour.area(outline)) * 0.4, contrast: contrast, in: changes) ? .gone : .unclear
    }
}

extension SearchScene {
    /// How much what lies within an outline differs from the table, on average.
    fileprivate func contrast(within outline: [SIMD2<Float>]) -> Float {
        guard let first = outline.first else { return 0 }
        let low = outline.reduce(first, simd_min), high = outline.reduce(first, simd_max)
        var sum = SIMD3<Float>.zero, n: Float = 0
        for y in stride(from: max(0, Int(low.y)), to: min(height, Int(high.y) + 1), by: 3) { for x in stride(from: max(0, Int(low.x)), to: min(width, Int(high.x) + 1), by: 3) where Contour.contains(outline, SIMD2(Float(x), Float(y))) {
            sum += table.color(y * width + x)
            n += 1
        } }
        return n > 0 ? simd_reduce_max(simd_abs(sum / n - 1)) : 0
    }

    /// Whether something lies where the table was bare `before`, on an area of so many pixels at least, and with so much `contrast`. Only the
    /// `cells` of a `Glance` matter that have changed: elsewhere, light bricks may be taken for the table in one picture and not in the next.
    fileprivate func hasMore(than before: SearchScene, by area: Float, contrast: Float, in cells: [Bool]) -> Bool {
        // Nothing can be said about pictures that do not lie exactly over each other.
        guard camera == before.camera, width == before.width, height == before.height else { return true }
        let block = 8, columns = width / block, rows = height / block, full = block * block
        let isNew = (0..<(columns * rows)).map { k -> Bool in
            let middle = SIMD2(Float(k % columns), Float(k / columns)) * Float(block) + Float(block / 2), start = k / columns * block * width + k % columns * block
            guard cells.isSet(at: photoPoint(middle) / (camera.center * 2)) else { return false }
            var bare = 0, change = SIMD4<Float>.zero
            for y in 0..<block { for x in 0..<block {
                let i = start + y * width + x
                if before.bare[i] { bare += 1 }
                change += SIMD4(table.colors[i]) - SIMD4(before.table.colors[i])
            } }
            let c = abs(change) / Float(full)
            return bare > full * 9 / 10 && max(c.x, c.y, c.z) > contrast
        }
        guard isNew.contains(true), let largest = Contour.around({ isNew[$1 * columns + $0] }, width: columns, height: rows).first else { return false }
        return abs(Contour.area(largest)) * Float(full) > max(area, Float(3 * full))
    }
}
#endif
