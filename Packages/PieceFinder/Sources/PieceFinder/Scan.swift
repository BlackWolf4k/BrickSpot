import Foundation
import simd

/// A photo of the table, turned so that the camera looks straight down, with everything the search looks up in it.
public struct SearchScene: Sendable {
    /// The camera as it really stands.
    public let camera: TableCamera
    /// The camera looking straight down.
    let overhead: Overhead
    /// Pixel below the camera in the turned picture.
    let center: SIMD2<Float>
    public let table: TableScene
    /// What kind of colour each pixel has, as in `Plastic.index`.
    let kinds: [UInt16]
    let edges: EdgeMap
    /// 0 to 1: how clear a line runs through a pixel; only the crest of each line counts.
    let lines: [Float]
    /// Where nothing but the plain table shows, in patches of some size: neither glare on plastic nor the seam between two pieces.
    let bare: [Bool]
    let bank: LineBank
    private let turn: simd_quatf

    public var width: Int { table.width }
    public var height: Int { table.height }

    /// Pixels per millimetre in the turned picture, however high the camera is.
    static let density: Float = 4.4

    public init(_ photo: Photo, camera: TableCamera) {
        self.camera = camera
        turn = camera.straighten
        // Large photos are made smaller by averaging, so that nothing is lost between the pixels.
        var picture = photo, shrink: Float = 1
        while Self.density * camera.distance * shrink < 0.6 * camera.focal { picture = picture.halved(); shrink *= 2 }
        let focal = camera.focal / shrink, middle = camera.center / shrink, f = Self.density * camera.distance, w = Float(picture.width), h = Float(picture.height), turn = turn
        // Where the corners of the photo end up.
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for c in [SIMD2<Float>(0, 0), SIMD2(w, 0), SIMD2(0, h), SIMD2(w, h)] {
            let v = turn.act(SIMD3((c.x - middle.x) / focal, (c.y - middle.y) / focal, 1)), q = SIMD2(v.x, v.y) / max(0.2, v.z) * f
            low = simd_min(low, q); high = simd_max(high, q)
        }
        let most = SIMD2(w, h) * (0.75 * f / focal)
        low = simd_max(low, -most).rounded(.down); high = simd_min(high, most).rounded(.up)
        center = -low
        let ow = Int(high.x - low.x), oh = Int(high.y - low.y), back = turn.inverse, corner = low
        var out = [SIMD4<UInt8>](repeating: SIMD4(0, 0, 0, 255), count: ow * oh)
        picture.pixels.withUnsafeBufferPointer { source in
            nonisolated(unsafe) let source = source
            let pw = Int(w), ph = Int(h)
            Parallel.rows(oh, &out, ow) { y, row in
                for x in 0..<ow {
                    let v = back.act(SIMD3((Float(x) + 0.5 + corner.x) / f, (Float(y) + 0.5 + corner.y) / f, 1))
                    let p = SIMD2(v.x, v.y) / v.z * focal + middle - 0.5
                    // Outside the photo everything goes on as at its rim.
                    let q = simd_clamp(p, .zero, SIMD2(Float(pw) - 1.001, Float(ph) - 1.001)), i = Int(q.x), j = Int(q.y), fx = q.x - Float(i), fy = q.y - Float(j), k = j * pw + i
                    func at(_ k: Int) -> SIMD4<Float> { SIMD4<Float>(source[k]) }
                    let c = (at(k) * (1 - fx) + at(k + 1) * fx) * (1 - fy) + (at(k + pw) * (1 - fx) + at(k + pw + 1) * fx) * fy
                    row[x] = SIMD4<UInt8>(c + 0.5)
                }
            }
        }
        let table = TableScene(Photo(width: ow, height: oh, pixels: out))
        self.table = table
        var kinds = [UInt16](repeating: 0, count: ow * oh)
        table.colors.withUnsafeBufferPointer { c in
            nonisolated(unsafe) let c = c
            Parallel.rows(oh, &kinds, ow) { y, row in for x in 0..<ow { row[x] = UInt16(Plastic.index(c[y * ow + x])) } }
        }
        self.kinds = kinds
        overhead = Overhead(focal: f, distance: camera.distance)
        let e = EdgeMap(table)
        edges = e
        lines = Self.lines(e)
        bare = Self.bare(table)
        bank = LineBank(e, lines)
    }

    static func bare(_ t: TableScene) -> [Bool] {
        let w = t.width, h = t.height, reach = 2
        var map = [Bool](repeating: false, count: w * h)
        t.colors.withUnsafeBufferPointer { c in
            nonisolated(unsafe) let c = c
            Parallel.rows(h, &map, w) { y, row in for x in 0..<w { let q = c[y * w + x], low = simd_reduce_min(q), high = simd_reduce_max(q); row[x] = low > 0.86 && high < 1.16 && high - low < 0.1 } }
        }
        // What is left after taking away everything narrower than five pixels.
        func pass(_ map: [Bool], along step: Int, all isAll: Bool) -> [Bool] {
            var out = [Bool](repeating: false, count: w * h)
            map.withUnsafeBufferPointer { m in
                nonisolated(unsafe) let m = m
                Parallel.rows(h, &out, w) { y, row in
                    guard step == 1 || y >= reach && y < h - reach else { return }
                    for x in (step == 1 ? reach : 0)..<(step == 1 ? w - reach : w) {
                        let i = y * w + x
                        var v = isAll
                        for k in -reach...reach where m[i + k * step] != isAll { v = !isAll; break }
                        row[x] = v
                    }
                }
            }
            return out
        }
        return pass(pass(pass(pass(map, along: 1, all: true), along: w, all: true), along: 1, all: false), along: w, all: false)
    }

    /// From the turned picture back to the pixel of the photo.
    public func photoPoint(_ q: SIMD2<Float>) -> SIMD2<Float> {
        let v = turn.inverse.act(SIMD3((q.x - center.x) / overhead.focal, (q.y - center.y) / overhead.focal, 1))
        return SIMD2(v.x, v.y) / v.z * camera.focal + camera.center
    }

    /// From a pixel of the photo to the turned picture.
    public func turnedPoint(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let v = turn.act(SIMD3((p.x - camera.center.x) / camera.focal, (p.y - camera.center.y) / camera.focal, 1))
        return SIMD2(v.x, v.y) / v.z * overhead.focal + center
    }

    /// From barely visible to a clear edge, in doublings of brightness per pixel.
    static let faint: Float = 0.03, clear: Float = 0.30

    static func lines(_ e: EdgeMap) -> [Float] {
        let w = e.width, h = e.height
        var out = [Float](repeating: 0, count: w * h)
        e.strength.withUnsafeBufferPointer { s in e.direction.withUnsafeBufferPointer { d in
            nonisolated(unsafe) let s = s, d = d
            Parallel.rows(h, &out, w) { y, row in
                guard y > 1, y < h - 2 else { return }
                for x in 2..<(w - 2) {
                    let i = y * w + x, v = s[i]
                    guard v > faint else { continue }
                    let a = d[i], step = Int(a.x.rounded()) + Int(a.y.rounded()) * w
                    guard v >= s[i + step], v > s[i - step] else { continue }
                    row[x] = min(1, log2(v / faint) / log2(clear / faint))
                }
            }
        } }
        return out
    }
}

/// Lines by direction at half the resolution, laid out so that many places can be compared with a pattern at once.
struct LineBank: Sendable {
    /// Directions cover half a turn, since it does not matter which side of a line is brighter.
    static let directions = 8, calm = 8, color = 9
    /// Room around the picture, so that patterns may reach beyond it.
    static let pad = 96

    /// Cells are 2 × 2 half-size pixels; each of the four pixels in a cell has its own plane.
    let columns: Int, rows: Int, stride: Int, plane: Int
    private(set) var values: [UInt8]

    init(_ e: EdgeMap, _ lines: [Float]) {
        let w = e.width / 4 * 2, h = e.height / 4 * 2, dirs = Self.directions, full = e.width
        columns = w / 2; rows = h / 2; stride = columns + 2 * Self.pad; plane = stride * (rows + 2 * Self.pad)
        // Strongest line of each direction in every block of 2 × 2 pixels.
        let small = Parallel.map(dirs) { o -> [UInt8] in
            let angle = Float(o) * .pi / Float(dirs), axis = SIMD2(cos(angle), sin(angle))
            // Full marks up to half a step off, nothing from one and a half steps.
            var share = [Float](repeating: 0, count: 257)
            for k in 0...256 { share[k] = max(0, min(1, 1.5 - acos(Float(k) / 256) / (.pi / Float(dirs)))) }
            var out = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w {
                var best: Float = 0
                for i in [2 * y * full + 2 * x, 2 * y * full + 2 * x + 1, (2 * y + 1) * full + 2 * x, (2 * y + 1) * full + 2 * x + 1] where lines[i] > 0 {
                    best = max(best, lines[i] * share[Int(abs(simd_dot(e.direction[i], axis)) * 256)])
                }
                out[y * w + x] = UInt8(best * 255)
            } }
            return Self.spread(out, w, h)
        }
        var calm = [UInt8](repeating: 0, count: w * h)
        for i in calm.indices { var m: UInt8 = 0; for o in small { m = max(m, o[i]) }; calm[i] = 255 - m }
        values = [UInt8](repeating: 0, count: (dirs + 1) * 4 * plane)
        for (k, m) in (small + [calm]).enumerated() { store(m, at: k, in: &values) }
    }

    /// Largest value around each pixel.
    private static func spread(_ v: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        var a = v, out = v
        for y in 0..<h { for x in 0..<w { a[y * w + x] = max(v[y * w + x], v[y * w + max(0, x - 1)], v[y * w + min(w - 1, x + 1)]) } }
        for y in 0..<h { for x in 0..<w { out[y * w + x] = max(a[y * w + x], a[max(0, y - 1) * w + x], a[min(h - 1, y + 1) * w + x]) } }
        return out
    }

    /// Lays out what is known about the colour of a piece in the same way.
    func colors(_ m: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 4 * plane)
        store(m, at: 0, in: &out)
        return out
    }

    private func store(_ m: [UInt8], at k: Int, in values: inout [UInt8]) {
        let w = columns * 2, stride = stride, plane = plane, pad = Self.pad
        values.withUnsafeMutableBufferPointer { out in
            for sub in 0..<4 {
                let start = (4 * k + sub) * plane
                for y in 0..<rows { for x in 0..<columns { out[start + (y + pad) * stride + x + pad] = m[(2 * y + sub / 2) * w + 2 * x + sub % 2] } }
            }
        }
    }

    /// Offset of a sample from the cell of the pattern's reference pixel.
    @inline(__always) func offset(_ map: Int, _ dx: Int, _ dy: Int) -> Int {
        (4 * map + 2 * (dy & 1) + (dx & 1)) * plane + (dy >> 1) * stride + (dx >> 1)
    }
}

/// What to look for: points on lines, in calm areas and of the right colour, relative to the table point under the piece.
struct Pattern: Sendable {
    /// Kept small, because many are stored: places in sixteenths of a pixel, angles in thousandths of a radian.
    struct Sample: Sendable {
        private let x: Int16, y: Int16, turn: Int16
        let map: UInt8

        init(at p: SIMD2<Float>, angle: Float, map: Int) {
            func small(_ v: Float) -> Int16 { Int16(max(-32000, min(32000, v.rounded()))) }
            x = small(p.x * 16); y = small(p.y * 16); turn = small(angle * 1000); self.map = UInt8(map)
        }

        var at: SIMD2<Float> { SIMD2(Float(x), Float(y)) / 16 }
        var angle: Float { Float(turn) / 1000 }
    }
    private let samples: [Sample]

    /// `view` was made at half resolution.
    init?(_ view: PieceView, origin: SIMD2<Float>) {
        var samples: [Sample] = [], noise = SystemRandom(seed: 11)
        func pick(_ points: [PieceView.Point], _ count: Int) -> [PieceView.Point] {
            guard points.count > count else { return points }
            var order = points
            for i in order.indices.reversed() where i > 0 { order.swapAt(i, min(i, Int((noise.next() + 1) / 2 * Float(i + 1)))) }
            // Evenly spread: as far apart as there is room for.
            var apart = Float(points.count) / Float(count) * 0.8, chosen: [PieceView.Point] = []
            for _ in 0..<5 {
                chosen.removeAll(keepingCapacity: true)
                for p in order where !chosen.contains(where: { simd_distance_squared($0.at, p.at) < apart * apart }) { chosen.append(p); if chosen.count == count { break } }
                if chosen.count >= count * 9 / 10 { break }
                apart *= 0.75
            }
            return chosen
        }
        func angle(_ n: SIMD2<Float>) -> Float { atan2(n.y, n.x) }
        for p in pick(view.outline, 44) { samples.append(Sample(at: p.at - origin, angle: angle(p.normal), map: 0)) }
        guard samples.count >= 12 else { return nil }
        for p in pick(view.inner.filter { $0.strength > 0.35 }, 28) { samples.append(Sample(at: p.at - origin, angle: angle(p.normal), map: 0)) }
        // Inside, well away from the lines for the calm ones.
        let w = view.width, h = view.height
        var calm: [PieceView.Point] = [], body: [PieceView.Point] = []
        for y in 4..<max(5, h - 4) { for x in 4..<max(5, w - 4) where view.triangles[y * w + x] >= 0 && (x + y) % 2 == 0 {
            let i = y * w + x, p = PieceView.Point(at: SIMD2(Float(x) + 0.5, Float(y) + 0.5) + view.corner, normal: .zero, strength: 0)
            if view.marks[i] == 0, view.marks[i - 1] != 1, view.marks[i + 1] != 1, view.marks[i - w] != 1, view.marks[i + w] != 1 { body.append(p) }
            var isCalm = true
            search: for b in -3...3 { for a in -3...3 where view.marks[i + b * w + a] != 0 { isCalm = false; break search } }
            if isCalm { calm.append(p) }
        } }
        for p in pick(calm, 24) { samples.append(Sample(at: p.at - origin, angle: 0, map: LineBank.calm)) }
        for p in pick(body, 28) { samples.append(Sample(at: p.at - origin, angle: 0, map: LineBank.color)) }
        self.samples = samples
    }

    /// Turned with the piece around the point below the camera; the places to look at among the lines and among the colours.
    func offsets(turnedBy a: Float, _ bank: LineBank) -> (lines: [Int], colors: [Int]) {
        // Counter-clockwise on the table; y points down in the picture.
        let c = cos(a), s = sin(a), step = Float.pi / Float(LineBank.directions)
        var lines: [Int] = [], colors: [Int] = []
        lines.reserveCapacity(samples.count)
        for p in samples {
            let at = p.at, x = Int((at.x * c + at.y * s).rounded()), y = Int((-at.x * s + at.y * c).rounded())
            if p.map == LineBank.color { colors.append(bank.offset(0, x, y)); continue }
            guard p.map == 0 else { lines.append(bank.offset(Int(p.map), x, y)); continue }
            var o = Int(((p.angle - a) / step).rounded()) % LineBank.directions
            if o < 0 { o += LineBank.directions }
            lines.append(bank.offset(o, x, y))
        }
        return (lines, colors)
    }
}

/// Patterns that were drawn before. The same parts are compared again and again, and drawing them would take most of the time.
final class PatternStore: @unchecked Sendable {
    static let shared = PatternStore()

    struct Key: Hashable, Sendable { let shape: Int32, pose: UInt8, ring: UInt8, view: UInt8, camera: Int16 }

    private final class Shelf {
        let lock = NSLock()
        var patterns: [Key: Pattern?] = [:]
    }
    private let shelves = (0..<32).map { _ in Shelf() }
    /// About a kilobyte each.
    private static let room = 80_000

    subscript(_ key: Key, _ draw: () -> Pattern?) -> Pattern? {
        let shelf = shelves[Int(UInt(bitPattern: key.hashValue) % 32)]
        if let known = shelf.lock.withLock({ shelf.patterns[key] }) { return known }
        let new = draw()
        shelf.lock.withLock {
            if shelf.patterns.count >= Self.room / 32 { shelf.patterns.removeAll(keepingCapacity: true) }
            shelf.patterns[key] = .some(new)
        }
        return new
    }
}

/// A first guess: which resting side, how far turned, and where.
struct Guess: Sendable {
    var pose: Int, angle: Float
    /// Table point below the middle of the piece, in pixels of the turned picture at full size.
    var at: SIMD2<Float>
    var score: Float
}

extension SearchScene {
    static let tile = 32

    /// Tiles with places where a piece could touch one of the given cells of a `Glance` at the photo.
    func tiles(touching cells: [Bool], _ shape: Shape) -> [Int] {
        let size = Float(Self.tile) * 4, w = (bank.columns + Self.tile - 1) / Self.tile, h = (bank.rows + Self.tile - 1) / Self.tile
        let grid = SIMD2(Float(Glance.columns), Float(Glance.rows)), reach = shape.radius * Self.density + Float(width) / grid.x
        let spots = cells.indices.filter { cells[$0] }.map { turnedPoint((SIMD2(Float($0 % Glance.columns), Float($0 / Glance.columns)) + 0.5) / grid * camera.center * 2) }
        return (0..<(w * h)).filter { t in
            let low = SIMD2(Float(t % w), Float(t / w)) * size
            return spots.contains { simd_distance($0, simd_clamp($0, low, low + size)) < reach }
        }
    }

    /// Compares a piece with every place in the picture, or in some tiles of it, turned every way, on each of its resting sides.
    func scan(_ shape: Shape, colors: [UInt8], tiles: [Int]? = nil, limit: Int) -> [Guess] {
        let half = overhead.scaled(0.5), tile = Self.tile, tilesX = (bank.columns + tile - 1) / tile, tilesY = (bank.rows + tile - 1) / tile, tiles = tiles ?? Array(0..<(tilesX * tilesY))
        // The farther from the middle of the picture, the more one sees of a piece's side. Ends of long pieces move faster.
        let reach = max(8, shape.radius * half.scale), step = min(Float(6) * .pi / 180, 2.4 / reach), turns = Int((2 * .pi / step).rounded(.up)), angle = 2 * Float.pi / Float(turns)
        let ring = Self.ring, middle = center / 2
        let rings = Int(simd_length(simd_max(middle, SIMD2(Float(bank.columns), Float(bank.rows)) * 2 - middle)) / ring) + 1
        let views = Self.views, wide = 2 * Float.pi / Float(views)
        @Sendable func away(_ t: Int) -> SIMD2<Float> { SIMD2(Float(t % tilesX * tile + tile / 2), Float(t / tilesX * tile + tile / 2)) * 2 - middle }
        @Sendable func ringNumber(_ t: Int) -> Int { min(rings - 1, Int((simd_length(away(t)) / ring).rounded())) }
        let poses = shape.poses, needed = Set(tiles.map(ringNumber))
        var drawings = Set<Drawing>()
        for p in poses.indices { for r in needed { for v in 0..<views { drawings.insert(drawing(poses[p], p, ring: r, view: v, half)) } } }
        let order = Array(drawings), patterns = Dictionary(uniqueKeysWithValues: zip(order, Parallel.map(order.count) { pattern(shape, order[$0], half) }))
        let known = poses.indices.map { p in (0..<rings).map { r in (0..<views).map { v in
            let d = drawing(poses[p], p, ring: r, view: v, half)
            return (d.view, patterns[d] ?? nil)
        } } }
        let found = Parallel.map(tiles.count) { n -> [Guess] in
            let t = tiles[n], i0 = t % tilesX * tile, j0 = t / tilesX * tile, away = away(t), r = ringNumber(t), azimuth = atan2(-away.y, away.x)
            var out: [Guess] = []
            for p in poses.indices { for k in 0..<turns {
                let (view, pattern) = known[p][r][Int((Float(k) * angle / wide).rounded()) % views]
                guard let pattern, let b = best(pattern.offsets(turnedBy: azimuth + Float(k) * angle - Float(view) * wide, bank), colors, column: i0, row: j0, rows: tile) else { continue }
                out.append(Guess(pose: p, angle: Float(k) * angle + azimuth, at: b.at, score: b.score))
            } }
            return Self.best(out, 40, step: angle)
        }
        return Self.best(found.flatMap { $0 }, limit, step: angle)
    }

    /// Compares a piece with the places at most `reach` pixels from `at`, turned by one of the given angles.
    func scan(_ shape: Shape, colors: [UInt8], around at: SIMD2<Float>, reach: Float, angles: [Float], poses: [Int], limit: Int) -> [Guess] {
        let half = overhead.scaled(0.5), away = (at - center) / 2, azimuth = atan2(-away.y, away.x), ring = Int((simd_length(away) / Self.ring).rounded()), wide = 2 * Float.pi / Float(Self.views), low = simd_max((at - reach) / 4, .zero), high = simd_min((at + reach) / 4, SIMD2(Float(bank.columns), Float(bank.rows)) - 1)
        guard low.x < high.x, low.y < high.y else { return [] }
        let i0 = Int(low.x), j0 = Int(low.y), rows = min(bank.rows - j0, Int(high.y) - j0 + 1), step = Float(6) * .pi / 180
        var out: [Guess] = []
        for p in poses { for a in angles {
            let view = Int(((a - azimuth) / wide).rounded()), d = drawing(shape.poses[p], p, ring: ring, view: (view % Self.views + Self.views) % Self.views, half)
            guard let offsets = pattern(shape, d, half)?.offsets(turnedBy: a - Float(d.view) * wide, bank) else { continue }
            for i in stride(from: i0, through: Int(high.x), by: 16) {
                guard let b = best(offsets, colors, column: i, row: j0, rows: rows), abs(b.at.x - at.x) <= reach + 4 else { continue }
                out.append(Guess(pose: p, angle: a, at: b.at, score: b.score))
            }
        } }
        return Self.best(out, limit, step: step)
    }

    /// Pieces are drawn at some distances from the point below the camera only, in pixels at half the resolution, and every few degrees; in
    /// between, the drawing is turned a little.
    private static let ring: Float = 60, views = 48

    private struct Drawing: Hashable, Sendable { let pose: Int, ring: Int, view: Int }

    /// The drawing that stands in for a view. The higher a piece is, and the farther from the middle, the more its top seems to lean outwards.
    /// That must not be off by much more than a pixel, but flat pieces look nearly the same from everywhere.
    private func drawing(_ pose: Shape.Pose, _ k: Int, ring: Int, view: Int, _ half: Overhead) -> Drawing {
        let ring = pose.top < 5.2 ? (ring + 1) / 2 * 2 : ring, lean = pose.top / (half.distance - pose.top) * Float(ring) * Self.ring
        guard ring > 0 else { return Drawing(pose: k, ring: 0, view: 0) }
        let spread = asin(min(1, 0.8 / lean)), count = [6, 8, 12, 16, 24].first { .pi / Float($0) <= spread } ?? Self.views, step = Self.views / count
        return Drawing(pose: k, ring: ring, view: (view + step / 2) / step * step % Self.views)
    }

    /// The piece as seen to the right of the point below the camera, at half the resolution.
    private func pattern(_ shape: Shape, _ d: Drawing, _ half: Overhead) -> Pattern? {
        PatternStore.shared[.init(shape: shape.id, pose: UInt8(d.pose), ring: UInt8(min(255, d.ring)), view: UInt8(d.view), camera: Int16(200 * log(half.distance))), {
            let pose = shape.poses[d.pose], origin = SIMD2(Float(d.ring) * Self.ring, 0)
            var place = half.place(origin)
            place.z = pose.height
            let turn = simd_quatf(angle: Float(d.view) * 2 * .pi / Float(Self.views), axis: SIMD3(0, 0, 1)) * pose.turn
            return PieceView(shape, Placement(turn: turn, at: place), half).flatMap { Pattern($0, origin: origin) }
        }]
    }

    /// Best of 32 cells in each of the given rows; how much of the pattern is there, and the place in the turned picture.
    private func best(_ offsets: (lines: [Int], colors: [Int]), _ colors: [UInt8], column: Int, row: Int, rows: Int) -> (at: SIMD2<Float>, score: Float)? {
        withUnsafeTemporaryAllocation(of: SIMD32<UInt16>.self, capacity: rows) { sums in
            for j in 0..<rows { sums[j] = .zero }
            let start = (row + LineBank.pad) * bank.stride + column + LineBank.pad, stride = bank.stride
            func add(_ values: [UInt8], _ offsets: [Int]) {
                values.withUnsafeBufferPointer { values in
                    let base = UnsafeRawPointer(values.baseAddress!) + start
                    for o in offsets {
                        var at = base + o
                        for j in 0..<rows { sums[j] &+= SIMD32<UInt16>(truncatingIfNeeded: at.loadUnaligned(as: SIMD32<UInt8>.self)); at += stride }
                    }
                }
            }
            add(bank.values, offsets.lines); add(colors, offsets.colors)
            var top: UInt16 = 0, found = 0
            for j in 0..<rows { let m = sums[j].max(); if m > top { top = m; found = j } }
            let score = Float(top) / Float(255 * (offsets.lines.count + offsets.colors.count))
            guard score > 0.4 else { return nil }
            var i = 0
            while sums[found][i] != top { i += 1 }
            return (SIMD2(Float(column + i), Float(row + found)) * 4, score)
        }
    }

    /// The best guesses, leaving out those that nearly repeat a better one.
    private static func best(_ all: [Guess], _ limit: Int, step: Float) -> [Guess] {
        var out: [Guess] = []
        for g in all.sorted(by: { $0.score > $1.score }) {
            var isNew = true, crowd = 0
            for o in out where simd_distance_squared(o.at, g.at) < 400 {
                if o.pose == g.pose, simd_distance_squared(o.at, g.at) < 100, abs(remainder(o.angle - g.angle, 2 * .pi)) < 2.1 * step { isNew = false; break }
                crowd += 1
            }
            // A few tries per place are enough, or one place would crowd out the others.
            if isNew, crowd < 5 { out.append(g); if out.count == limit { break } }
        }
        return out
    }

    /// What the pixels say about a colour, at half resolution, as bytes, laid out for the scan.
    func colorMap(_ values: [Int8]) -> [UInt8] {
        let w = bank.columns * 2, h = bank.rows * 2, full = table.width, low = Int(-2 * Evidence.steps), high = Int(0.7 * Evidence.steps), scale = 255 / Float(4 * (high - low))
        var out = [UInt8](repeating: 0, count: w * h)
        values.withUnsafeBufferPointer { v in
            nonisolated(unsafe) let v = v
            Parallel.rows(h, &out, w) { y, row in
                for x in 0..<w {
                    let i = 2 * y * full + 2 * x
                    var sum = -4 * low
                    for k in [i, i + 1, i + full, i + full + 1] { sum += max(low, min(high, Int(v[k]))) }
                    row[x] = UInt8(Float(sum) * scale)
                }
            }
        }
        return bank.colors(out)
    }
}
