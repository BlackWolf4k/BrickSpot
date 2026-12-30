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
    let edges: EdgeMap
    /// Lines that speak against a piece that has none there. If the table is seen in two lights, both pictures have to show them.
    private(set) var strays: Field<Float>
    /// Where nothing but the plain table shows, in patches of some size: neither glare on plastic nor the seam between two pieces.
    let bare: Field<Bool>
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
        let ow = Int(high.x - low.x), oh = Int(high.y - low.y), turned = Field<SIMD4<UInt8>>(ow * oh)
        let how = Turn(back: simd_float3x3(turn.inverse), corner: low, middle: middle, focal: f, photoFocal: focal, photoWidth: UInt32(picture.width), photoHeight: UInt32(picture.height), width: UInt32(ow))
        table = TableScene(turned, width: ow, height: oh, after: [.init("straighten", [Field(picture.pixels), turned], how, over: (ow, oh))])
        overhead = Overhead(focal: f, distance: camera.distance)
        edges = EdgeMap(table)
        strays = edges.lines
        bare = Self.bare(table)
        bank = LineBank(edges)
    }

    /// Compares it with another picture of the same table, taken from the same place in another light. What only one of them shows is no line on a
    /// piece, but a reflection or a shadow.
    mutating func compare(with other: SearchScene) {
        guard other.width == width, other.height == height else { return }
        let both = Field<Float>(width * height)
        Graphics.shared.run([.init("common", [edges.lines, other.edges.lines, both], SIMD2(UInt32(width), UInt32(height)), over: (width, height))])
        strays = both
    }

    /// As in `Programs`.
    private struct Turn { let back: simd_float3x3, corner: SIMD2<Float>, middle: SIMD2<Float>, focal: Float, photoFocal: Float, photoWidth: UInt32, photoHeight: UInt32, width: UInt32 }
    private struct Spread { let width: UInt32, height: UInt32, dx: Int32, dy: Int32, wanted: Int32 }

    private static func bare(_ t: TableScene) -> Field<Bool> {
        let w = t.width, h = t.height, map = Field<Bool>(w * h), other = Field<Bool>(w * h)
        func spread(_ from: Field<Bool>, _ to: Field<Bool>, _ dx: Int32, _ dy: Int32, _ wanted: Int32) -> Graphics.Step { .init("spread", [from, to], Spread(width: UInt32(w), height: UInt32(h), dx: dx, dy: dy, wanted: wanted), over: (w, h)) }
        // What is left after taking away everything narrower than five pixels.
        Graphics.shared.run([.init("bare", [t.colors, map], SIMD2(UInt32(w), UInt32(h)), over: (w, h)), spread(map, other, 1, 0, 1), spread(other, map, 0, 1, 1), spread(map, other, 1, 0, 0), spread(other, map, 0, 1, 0)])
        return map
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
}

/// Lines by direction at half the resolution, laid out so that many places can be compared with a pattern at once.
struct LineBank: Sendable {
    /// Directions cover half a turn, since it does not matter which side of a line is brighter.
    static let directions = 8, calm = 8, color = 9
    /// Room around the picture, so that patterns may reach beyond it.
    static let pad = 96

    /// Cells are 2 × 2 half-size pixels; each of the four pixels in a cell has its own plane.
    let columns: Int, rows: Int, stride: Int, plane: Int
    let values: Field<UInt8>
    private let layout: Layout

    /// As in `Programs`.
    private struct Layout { let width: UInt32, columns: UInt32, rows: UInt32, stride: UInt32, plane: UInt32, pad: UInt32 }

    /// What a line counts for a direction, by the cosine of the angle between: in full up to half a step off, nothing from one and a half steps.
    private static let share = Field((0...256).map { max(0, min(1, 1.5 - acos(Float($0) / 256) / (.pi / Float(directions)))) })

    init(_ e: EdgeMap) {
        columns = e.width / 4; rows = e.height / 4; stride = columns + 2 * Self.pad; plane = stride * (rows + 2 * Self.pad)
        layout = Layout(width: UInt32(e.width), columns: UInt32(columns), rows: UInt32(rows), stride: UInt32(stride), plane: UInt32(plane), pad: UInt32(Self.pad))
        // Strongest line of each direction in every block of 2 × 2 pixels, eight bytes for each.
        let small = Field<SIMD8<UInt8>>(columns * 2 * rows * 2)
        values = Field((Self.directions + 1) * 4 * plane)
        Graphics.shared.run([.init("directions", [e.lines, e.direction, small, Self.share], layout, over: (columns * 2, rows * 2)), .init("bank", [small, values], layout, over: (stride * 2, plane / stride * 2))])
    }

    /// Lays out what the pixels say about the colour of a piece in the same way, as bytes; `values` are counted from `range`.x to `range`.y.
    func laidOut(_ values: Field<Int8>, _ range: SIMD2<Int32>) -> (step: Graphics.Step, map: Field<UInt8>) {
        let map = Field<UInt8>(4 * plane)
        return (.init("layOut", [values, map], layout, range, over: (stride * 2, plane / stride * 2)), map)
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
    let samples: [Sample]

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
    func scan(_ shape: Shape, colors: Field<UInt8>, tiles: [Int]? = nil, limit: Int) -> [Guess] {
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
        // All patterns in one long list, and which of them stands in for which side, distance and turn.
        var samples: [Pattern.Sample] = [], firsts: [Drawing: Int] = [:]
        for d in order { if let p = patterns[d] ?? nil { firsts[d] = samples.count; samples += p.samples } }
        guard !samples.isEmpty, !tiles.isEmpty else { return [] }
        let known = poses.indices.flatMap { p in (0..<rings).flatMap { r in (0..<turns).map { k -> Turned in
            let d = drawing(poses[p], p, ring: r, view: Int((Float(k) * angle / wide).rounded()) % views, half)
            return Turned(first: Int32(firsts[d] ?? 0), count: Int32((patterns[d] ?? nil)?.samples.count ?? 0), angle: Float(k) * angle - Float(d.view) * wide)
        } } }
        let spots = tiles.map { t in Spot(column: UInt32(t % tilesX * tile + LineBank.pad), row: UInt32(t / tilesX * tile + LineBank.pad), ring: UInt32(ringNumber(t)), azimuth: atan2(-away(t).y, away(t).x)) }
        let tops = Field<UInt32>(poses.count * turns * tiles.count), fields: [any GraphicsField] = [bank.values, colors, Field(samples), Field(known), Field(spots), tops]
        // One side at a time, so that the screen does not have to wait.
        Graphics.shared.run(poses.indices.map { p in
            .init("compare", fields, Scan(stride: UInt32(bank.stride), plane: UInt32(bank.plane), known: UInt32(p * rings * turns), turns: UInt32(turns), tops: UInt32(p * turns * tiles.count)), over: (tiles.count, turns), group: tile)
        }, isLong: true)
        let found = Parallel.map(tiles.count) { n -> [Guess] in
            var out: [Guess] = []
            for p in poses.indices { for k in 0..<turns {
                let top = tops[(p * turns + k) * tiles.count + n], count = known[(p * rings + Int(spots[n].ring)) * turns + k].count, score = Float(top >> 16) / Float(255 * max(1, count))
                guard score > Self.least else { continue }
                let place = SIMD2(Float(tiles[n] % tilesX * tile + Int(top & 31)), Float(tiles[n] / tilesX * tile + 31 - Int(top >> 8 & 31)))
                out.append(Guess(pose: p, angle: Float(k) * angle + spots[n].azimuth, at: place * 4, score: score))
            } }
            return Self.best(out, 40, step: angle)
        }
        return Self.best(found.flatMap { $0 }, limit, step: angle)
    }

    /// As in `Programs`.
    private struct Turned { let first: Int32, count: Int32, angle: Float }
    private struct Spot { let column: UInt32, row: UInt32, ring: UInt32, azimuth: Float }
    private struct Scan { let stride: UInt32, plane: UInt32, known: UInt32, turns: UInt32, tops: UInt32 }

    /// How much of a pattern has to be there at least.
    private static let least: Float = 0.4

    /// Compares a piece with the places at most `reach` pixels from `at`, turned by one of the given angles.
    func scan(_ shape: Shape, colors: Field<UInt8>, around at: SIMD2<Float>, reach: Float, angles: [Float], poses: [Int], limit: Int) -> [Guess] {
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
            return PieceView(shape, Placement(turn: turn, at: place), half, pose: d.pose).flatMap { Pattern($0, origin: origin) }
        }]
    }

    /// Best of 32 cells in each of the given rows; how much of the pattern is there, and the place in the turned picture.
    private func best(_ offsets: (lines: [Int], colors: [Int]), _ colors: Field<UInt8>, column: Int, row: Int, rows: Int) -> (at: SIMD2<Float>, score: Float)? {
        withUnsafeTemporaryAllocation(of: SIMD32<UInt16>.self, capacity: rows) { sums in
            for j in 0..<rows { sums[j] = .zero }
            let start = (row + LineBank.pad) * bank.stride + column + LineBank.pad, stride = bank.stride
            func add(_ values: Field<UInt8>, _ offsets: [Int]) {
                values.withPointer { values in
                    let base = UnsafeRawPointer(values) + start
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
            guard score > Self.least else { return nil }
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
}
