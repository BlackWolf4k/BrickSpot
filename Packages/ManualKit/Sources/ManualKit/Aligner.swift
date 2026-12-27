import Foundation

/// How an earlier drawing lies inside a later one: later = zoom × earlier + offset + shift. Small drawings share one scale, but large ones
/// are fitted to the page and show a slight perspective.
struct Alignment: Sendable {
    var offset: SIMD2<Int32>
    /// Share of the earlier drawing that is still visible at the same place; negative when most of it has vanished.
    var score: Float
    var zoom: Float = 1
    /// What perspective adds, for every square tile of the later drawing.
    var shifts: Shifts?

    struct Shifts: Sendable {
        static let tile = 48
        let columns: Int
        var values: [SIMD2<Int32>]
    }

    /// The place in the earlier drawing that shows up at a pixel of the later one.
    @inline(__always)
    func source(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        if zoom == 1, shifts == nil { return (x - Int(offset.x), y - Int(offset.y)) }
        var dx = Int32(x) - offset.x, dy = Int32(y) - offset.y
        if let shifts {
            let k = y / Shifts.tile * shifts.columns + x / Shifts.tile
            if k >= 0, k < shifts.values.count { dx -= shifts.values[k].x; dy -= shifts.values[k].y }
        }
        return (Int((Float(dx) / zoom).rounded()), Int((Float(dy) / zoom).rounded()))
    }

    /// The place in the later drawing where a pixel of the earlier one shows up.
    func target(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        if zoom == 1, shifts == nil { return (x + Int(offset.x), y + Int(offset.y)) }
        let px = Int((Float(x) * zoom).rounded()) + Int(offset.x), py = Int((Float(y) * zoom).rounded()) + Int(offset.y)
        guard let shifts, px >= 0, py >= 0, px / Shifts.tile < shifts.columns else { return (px, py) }
        let k = py / Shifts.tile * shifts.columns + px / Shifts.tile
        return k < shifts.values.count ? (px + Int(shifts.values[k].x), py + Int(shifts.values[k].y)) : (px, py)
    }
}

/// A drawing prepared for fast comparison.
struct AlignmentPlate: Sendable {
    struct Sample: Sendable { var x: Int32, y: Int32, color: RGB }
    /// A shrunken copy with sample points on everything that is drawn.
    struct Level: Sendable { let factor: Int32, picture: Bitmap, samples: [Sample] }

    let width: Int
    let height: Int
    let pixels: [RGB]
    let background: RGB
    /// Smallest first.
    let levels: [Level]
    /// From this number of drawn pixels on, a drawing may have been zoomed to fit its page.
    static let large = 9000
    /// Points on lines and points on flat areas, spread evenly over the drawing.
    let lines: [Sample]
    let flats: [Sample]
    /// Points in the middle of lines. Those at the side are blended with the surface and would fit anywhere on it.
    let cores: [Sample]
    /// Many more of them, for large drawings only.
    let manyCores: [Sample]
    /// Share of the drawn pixels per rough colour.
    let palette: [Float]
    /// Number of drawn pixels.
    let coverage: Int

    /// `island` limits the plate to one separate part of the drawing.
    init(_ whole: Bitmap, faces: FaceMap, map: InkMap, background: RGB, island: (Islands, Int)? = nil) {
        var bitmap = whole
        if let (islands, k) = island { for i in bitmap.pixels.indices where islands.labels[i] != k { bitmap.pixels[i] = background } }
        width = bitmap.width
        height = bitmap.height
        pixels = bitmap.pixels
        self.background = background
        var lines: [Sample] = [], flats: [Sample] = [], cores: [Sample] = [], counts = [Float](repeating: 0, count: 512), drawn = 0
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x
            if map.overlay[i] || map.area[i] == InkMap.Area.background { continue }
            if let (islands, k) = island, islands.labels[i] != k { continue }
            let p = pixels[i]
            drawn += 1
            counts[Int(p.r >> 5) << 6 | Int(p.g >> 5) << 3 | Int(p.b >> 5)] += 1
            let s = Sample(x: Int32(x), y: Int32(y), color: p)
            if faces.labels[i] == FaceMap.ink {
                lines.append(s)
                var isCore = true
                for yy in max(0, y - 2)...min(height - 1, y + 2) { for xx in max(0, x - 2)...min(width - 1, x + 2) where isCore {
                    let f = Int(faces.labels[yy * width + xx])
                    if f > 0, faces.faces[f - 1].color.distance(to: p) < 110 { isCore = false }
                } }
                if isCore { cores.append(s) }
            } else if (x * 7 + y * 3) % 5 == 0 { flats.append(s) }
        } }
        coverage = drawn
        palette = counts.map { $0 / Float(max(1, drawn)) }
        self.lines = Self.spread(lines, 700)
        self.flats = Self.spread(flats, 420)
        self.cores = Self.spread(cores, 420)
        manyCores = drawn > Self.large ? Self.spread(cores, 6000) : []
        levels = (bitmap.width * bitmap.height > 45_000 ? [8, 4] : [4]).map { k in
            let small = bitmap.resized(width: max(1, bitmap.width / k), height: max(1, bitmap.height / k))
            var samples: [Sample] = []
            for y in 0..<small.height { for x in 0..<small.width {
                let p = small[x, y]
                if p.distance(to: background) < 30 || Int(p.r) - Int(max(p.g, p.b)) > 45 && p.g < 90 || Int(p.g) - Int(max(p.r, p.b)) > 20 { continue }
                samples.append(Sample(x: Int32(x), y: Int32(y), color: p))
            } }
            return Level(factor: Int32(k), picture: small, samples: Self.spread(samples, k == 8 ? 220 : 340))
        }
    }

    /// Evenly thinned, then shuffled in a fixed way so that a bad position shows after a few points.
    private static func spread(_ v: [Sample], _ limit: Int) -> [Sample] {
        let t = v.count > limit ? (0..<limit).map { v[$0 * v.count / limit] } : v, n = t.count
        guard n > 2 else { return t }
        var step = max(1, Int(Double(n) * 0.618))
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        while gcd(step, n) != 1 { step += 1 }
        return (0..<n).map { t[$0 * step % n] }
    }
}

enum Aligner {
    /// The largest score `earlier` could possibly reach in `later`, judged by colours alone.
    static func ceiling(_ earlier: AlignmentPlate, _ later: AlignmentPlate) -> Float {
        let ratio = Float(later.coverage) / Float(max(1, earlier.coverage))
        var total: Float = 0
        for r in 0..<8 { for g in 0..<8 { for b in 0..<8 {
            let want = earlier.palette[r << 6 | g << 3 | b]
            guard want > 0.002 else { total += want; continue }
            var have: Float = 0
            for rr in max(0, r - 1)...min(7, r + 1) { for gg in max(0, g - 1)...min(7, g + 1) { for bb in max(0, b - 1)...min(7, b + 1) { have += later.palette[rr << 6 | gg << 3 | bb] } } }
            total += min(want, have * ratio)
        } } }
        return total
    }

    /// Finds `earlier` inside `later`.
    static func align(_ earlier: AlignmentPlate, in later: AlignmentPlate) -> Alignment? {
        guard ceiling(earlier, later) > 0.42 else { return nil }
        // Both plates have the 1/4 level; only large ones also have 1/8.
        let first = earlier.levels.count == 2 && later.levels.count == 2 ? 0 : 1
        let a = first == 0 ? earlier.levels[0] : earlier.levels.last!, b = first == 0 ? later.levels[0] : later.levels.last!
        guard a.samples.count > 20, b.picture.width > 3, b.picture.height > 3 else { return nil }
        let w = a.picture.width, h = a.picture.height
        let mx = max(5, w * 3 / 10), my = max(5, h * 3 / 10)
        var spots = search(a.samples, b.picture, later.background, x: min(-mx, b.picture.width - w - mx)...max(mx, b.picture.width - w + mx), y: min(-my, b.picture.height - h - my)...max(my, b.picture.height - h + my), keep: first == 0 ? 10 : 6)
        if first == 0 {
            let fine = earlier.levels[1], target = later.levels[1]
            spots = spots.flatMap { s in search(fine.samples, target.picture, later.background, x: Int(s.x) * 2 - 2...Int(s.x) * 2 + 2, y: Int(s.y) * 2 - 2...Int(s.y) * 2 + 2, keep: 1) }
        }
        var top: Alignment?
        for s in spots.sorted(by: { $0.hits > $1.hits }).prefix(4) {
            let r = refine(SIMD2(s.x, s.y) &* 4, earlier, later)
            if r.score > (top?.score ?? -1) { top = r }
        }
        return top
    }

    /// Finds a large drawing that was zoomed a little, and works out what perspective did to it.
    static func alignZoomed(_ earlier: AlignmentPlate, in later: AlignmentPlate) -> Alignment? {
        guard earlier.levels.count == 2, later.levels.count == 2, !earlier.manyCores.isEmpty, ceiling(earlier, later) > 0.42 else { return nil }
        func scaled(_ v: [AlignmentPlate.Sample], _ z: Float) -> [AlignmentPlate.Sample] { v.map { .init(x: Int32((Float($0.x) * z).rounded()), y: Int32((Float($0.y) * z).rounded()), color: $0.color) } }
        let a = earlier.levels[0], b = later.levels[0].picture
        var spots: [(zoom: Float, spot: Spot)] = []
        for k in -7...7 {
            let z = 1 + 0.02 * Float(k), w = Int(Float(a.picture.width) * z), h = Int(Float(a.picture.height) * z), mx = w * 3 / 10, my = h * 3 / 10
            spots += search(scaled(a.samples, z), b, later.background, x: min(-mx, b.width - w - mx)...max(mx, b.width - w + mx), y: min(-my, b.height - h - my)...max(my, b.height - h + my), keep: 2).map { (z, $0) }
        }
        let fine = earlier.levels[1], target = later.levels[1].picture
        var closer: [(zoom: Float, spot: Spot)] = []
        for s in spots.sorted(by: { $0.spot.hits > $1.spot.hits }).prefix(6) {
            for d in [Float(-0.01), 0, 0.01] {
                let z = s.zoom + d
                closer += search(scaled(fine.samples, z), target, later.background, x: Int(s.spot.x) * 2 - 2...Int(s.spot.x) * 2 + 2, y: Int(s.spot.y) * 2 - 2...Int(s.spot.y) * 2 + 2, keep: 1).map { (z, $0) }
            }
        }
        var best: Alignment?
        for s in closer.sorted(by: { $0.spot.hits > $1.spot.hits }).prefix(4) {
            var here = Alignment(offset: SIMD2(s.spot.x, s.spot.y) &* 4, score: -1, zoom: s.zoom)
            for (radius, dz) in [(Int32(4), Float(0.005)), (2, 0.0025)] {
                let from = here
                for z in [from.zoom - dz, from.zoom, from.zoom + dz] {
                    let points = scaled(earlier.cores, z)
                    for dy in -radius...radius { for dx in -radius...radius {
                        let o = from.offset &+ SIMD2(dx, dy), v = hits(points, o, later)
                        if v > here.score { here = Alignment(offset: o, score: v, zoom: z) }
                    } }
                }
            }
            if here.score > best?.score ?? 0.12 { best = here }
        }
        guard var found = best else { return nil }
        found.shifts = shifts(earlier, later, found)
        return found
    }

    private static func hits(_ points: [AlignmentPlate.Sample], _ o: SIMD2<Int32>, _ later: AlignmentPlate) -> Float {
        let w = Int32(later.width), h = Int32(later.height)
        var good = 0, bad = 0
        for p in points {
            let x = p.x + o.x, y = p.y + o.y
            guard x >= 0, y >= 0, x < w, y < h else { continue }
            let c = later.pixels[Int(y &* w &+ x)]
            if c.distance(to: p.color) <= 90 { good += 1 } else if c.distance(to: later.background) <= 16 { bad += 1 }
        }
        return Float(good - bad) / Float(max(1, points.count))
    }

    /// Follows the lines from tile to tile, starting where both drawings agree best, because perspective moves far corners by several pixels.
    private static func shifts(_ earlier: AlignmentPlate, _ later: AlignmentPlate, _ a: Alignment) -> Alignment.Shifts {
        let tile = Alignment.Shifts.tile, w = later.width, h = later.height, columns = (w + tile - 1) / tile, rows = (h + tile - 1) / tile
        var lists = [[AlignmentPlate.Sample]](repeating: [], count: columns * rows)
        for p in earlier.manyCores {
            let t = a.target(Int(p.x), Int(p.y))
            if t.x >= 0, t.y >= 0, t.x < w, t.y < h { lists[t.y / tile * columns + t.x / tile].append(.init(x: Int32(t.x), y: Int32(t.y), color: p.color)) }
        }
        func share(_ k: Int, _ d: SIMD2<Int32>) -> Float { lists[k].isEmpty ? 0 : hits(lists[k], d, later) }
        var out = [SIMD2<Int32>](repeating: SIMD2(0, 0), count: columns * rows), trust = [Float](repeating: -1, count: columns * rows)
        guard let seed = lists.indices.filter({ lists[$0].count >= 20 }).max(by: { share($0, SIMD2(0, 0)) < share($1, SIMD2(0, 0)) }) else { return .init(columns: columns, values: out) }
        trust[seed] = 1
        var waiting = Set(lists.indices)
        waiting.remove(seed)
        while !waiting.isEmpty {
            // Next comes the tile whose neighbours are known best.
            func support(_ k: Int) -> [(shift: SIMD2<Int32>, trust: Float)] {
                let x = k % columns, y = k / columns
                var v: [(shift: SIMD2<Int32>, trust: Float)] = []
                for yy in max(0, y - 1)...min(rows - 1, y + 1) { for xx in max(0, x - 1)...min(columns - 1, x + 1) { let j = yy * columns + xx; if j != k, trust[j] > 0 { v.append((out[j], trust[j])) } } }
                return v
            }
            guard let k = waiting.max(by: { let p = support($0).reduce(0) { $0 + $1.trust } * Float(min(40, lists[$0].count)), q = support($1).reduce(0) { $0 + $1.trust } * Float(min(40, lists[$1].count)); return (p, $0) < (q, $1) }) else { break }
            waiting.remove(k)
            let near = support(k), weight = near.reduce(0) { $0 + $1.trust }
            guard weight > 0 else { trust[k] = 0; continue }
            let sum = near.reduce(SIMD2<Float>(0, 0)) { $0 + SIMD2(Float($1.shift.x), Float($1.shift.y)) * $1.trust } / weight
            let start = SIMD2(Int32(sum.x.rounded()), Int32(sum.y.rounded()))
            var best = start, top = share(k, start)
            for dy in Int32(-3)...3 { for dx in Int32(-3)...3 where dx != 0 || dy != 0 {
                let v = share(k, start &+ SIMD2(dx, dy)) - 0.015 * Float(abs(dx) + abs(dy))
                if v > top { top = v; best = start &+ SIMD2(dx, dy) }
            } }
            let isClear = lists[k].count >= 12 && top > 0.3
            out[k] = isClear ? best : start
            trust[k] = isClear ? top : 0.05
        }
        return .init(columns: columns, values: out)
    }

    /// Sample points of a part, mixed so that every stretch of the list covers all of it.
    private struct Probe {
        var points: [(x: Int32, y: Int32, color: RGB, isLine: Bool)] = []
        private var lineCount = 0

        init(_ part: AlignmentPlate, limit: Int, lines: Bool = true, zoom: Float = 1) {
            let cores = lines ? part.cores : []
            for k in 0..<max(cores.count, part.flats.count) where points.count < limit {
                if k < cores.count { let p = cores[k]; points.append((p.x, p.y, p.color, true)); lineCount += 1 }
                if k < part.flats.count { let p = part.flats[k]; points.append((p.x, p.y, p.color, false)) }
            }
            if zoom != 1 { for i in points.indices { points[i].x = Int32((Float(points[i].x) * zoom).rounded()); points[i].y = Int32((Float(points[i].y) * zoom).rounded()) } }
        }

        /// Share of the part that shows up among the changed pixels; bare paper counts against it, being covered does not. Lines count for more,
        /// because flat areas fit anywhere on a surface of the same colour. Gives up early when `limit` is out of reach.
        func score(_ o: SIMD2<Int32>, _ later: AlignmentPlate, _ changed: [Bool], atLeast limit: Float) -> Float {
            let w = Int32(later.width), h = Int32(later.height), count = points.count
            var hits = 0, onLines = 0, n = 0
            return later.pixels.withUnsafeBufferPointer { px in changed.withUnsafeBufferPointer { changed in points.withUnsafeBufferPointer { points in
                while n < count {
                    let p = points[n], x = p.x + o.x, y = p.y + o.y
                    n += 1
                    if x >= 0, y >= 0, x < w, y < h {
                        let i = Int(y &* w &+ x), c = px[i]
                        if c.distance(to: later.background) <= 16 { hits -= 1; if p.isLine { onLines -= 1 } }
                        else if changed[i], c.distance(to: p.color) <= (p.isLine ? 90 : 36) { hits += 1; if p.isLine { onLines += 1 } }
                    } else { hits -= 1; if p.isLine { onLines -= 1 } }
                    if n % 20 == 0, Float(hits + count - n) < limit * Float(count) || (n == 20 && hits < 2) || (n == 40 && Float(hits) < limit * 16) { return -1 }
                }
                let lines = Float(onLines) / Float(max(1, lineCount)), flats = Float(hits - onLines) / Float(max(1, count - lineCount))
                return lineCount == 0 ? flats : 0.65 * lines + 0.35 * flats
            } } }
        }
    }

    /// Finds where a floating part went. It slides along one of the three building directions until it meets the model, so it is looked for
    /// along those lines, and only among pixels that have changed.
    static func follow(_ part: AlignmentPlate, from start: SIMD2<Int32>, in later: AlignmentPlate, changed: [Bool], zoom: Float) -> Alignment? {
        let probe = Probe(part, limit: 360, zoom: zoom)
        guard probe.points.count > 24 else { return nil }
        var best = Alignment(offset: start, score: 0.2, zoom: zoom)
        let reach = max(later.width, later.height) * 3 / 4
        for (dx, dy) in [(0.0, 1.0), (0.927, -0.375), (0.774, 0.633), (0.927, 0.375), (0.774, -0.633)] {
            for t in -reach...reach where abs(t) > 3 {
                let x = Int32((dx * Double(t)).rounded()), y = Int32((dy * Double(t)).rounded())
                for jy in Int32(-1)...1 { for jx in Int32(-1)...1 where dx == 0 || jx == 0 {
                    let o = start &+ SIMD2(x + jx, y + jy), s = probe.score(o, later, changed, atLeast: best.score)
                    if s > best.score { best = Alignment(offset: o, score: s, zoom: zoom) }
                } }
            }
        }
        return best.score > 0.2 ? best : nil
    }

    /// Finds a finished sub-build where it is attached to the model: anywhere within `bounds`, but only among pixels that have changed.
    static func place(_ part: AlignmentPlate, in later: AlignmentPlate, changed: [Bool], bounds: PixelRect, zoom: Float, atLeast limit: Float) -> Alignment? {
        let rough = Probe(part, limit: 160, lines: false, zoom: zoom), fine = Probe(part, limit: 500, zoom: zoom)
        let w = Int(Float(part.width) * zoom), h = Int(Float(part.height) * zoom)
        guard rough.points.count > 24 else { return nil }
        // Flat areas forgive a shift of a pixel, so every second position is enough at first.
        var spots: [Alignment] = []
        for y in stride(from: bounds.y - h / 2, through: bounds.maxY - h / 2, by: 2) {
            for x in stride(from: bounds.x - w / 2, through: bounds.maxX - w / 2, by: 2) {
                let o = SIMD2(Int32(x), Int32(y)), s = rough.score(o, later, changed, atLeast: max(limit * 0.8, spots.count == 6 ? spots[5].score : 0))
                guard s > 0 else { continue }
                if let k = spots.firstIndex(where: { abs($0.offset.x - o.x) <= 3 && abs($0.offset.y - o.y) <= 3 }) { if s > spots[k].score { spots[k] = Alignment(offset: o, score: s) } }
                else { spots.append(Alignment(offset: o, score: s)) }
                spots.sort { $0.score > $1.score }
                if spots.count > 6 { spots.removeLast() }
            }
        }
        var best: Alignment?
        for s in spots { for dy in Int32(-2)...2 { for dx in Int32(-2)...2 {
            let o = s.offset &+ SIMD2(dx, dy), v = fine.score(o, later, changed, atLeast: max(limit, best?.score ?? 0))
            if v > max(limit, best?.score ?? 0) { best = Alignment(offset: o, score: v, zoom: zoom) }
        } } }
        return best
    }

    private struct Spot { var hits: Int, x: Int32, y: Int32 }

    private static func search(_ samples: [AlignmentPlate.Sample], _ picture: Bitmap, _ background: RGB, x: ClosedRange<Int>, y: ClosedRange<Int>, keep: Int) -> [Spot] {
        let w = Int32(picture.width), h = Int32(picture.height), count = samples.count
        var best: [Spot] = []
        picture.pixels.withUnsafeBufferPointer { px in samples.withUnsafeBufferPointer { pts in
            for dy in y { for dx in x {
                var hits = 0, n = 0
                let ox = Int32(dx), oy = Int32(dy)
                while n < count {
                    let p = pts[n]
                    let qx = p.x + ox, qy = p.y + oy
                    if qx >= 0, qy >= 0, qx < w, qy < h {
                        let q = px[Int(qy &* w &+ qx)]
                        if q.distance(to: p.color) <= 45 { hits += 2 } else if q.distance(to: background) <= 16 { hits -= 2 }
                    } else { hits -= 1 }
                    n += 1
                    if n == 20, hits < 4 { break }
                    if n == 60, hits < 24 { break }
                }
                if n < count { continue }
                if best.count == keep, hits <= best[keep - 1].hits { continue }
                if let near = best.firstIndex(where: { abs($0.x - ox) <= 1 && abs($0.y - oy) <= 1 }) {
                    if hits > best[near].hits { best[near] = Spot(hits: hits, x: ox, y: oy) }
                } else { best.append(Spot(hits: hits, x: ox, y: oy)) }
                best.sort { $0.hits > $1.hits }
                if best.count > keep { best.removeLast() }
            } }
        } }
        return best
    }

    /// Slides the earlier drawing by whole pixels until its lines fall on the later drawing's lines.
    private static func refine(_ start: SIMD2<Int32>, _ earlier: AlignmentPlate, _ later: AlignmentPlate) -> Alignment {
        var best = Alignment(offset: start, score: -.infinity)
        // A quarter of the points finds the place, all of them give the score.
        for (radius, stride) in [(Int32(4), 4), (1, 1)] {
            let from = best.offset
            var top = Alignment(offset: from, score: -.infinity)
            for dy in -radius...radius { for dx in -radius...radius {
                let o = from &+ SIMD2(dx, dy), s = score(o, earlier, later, stride)
                if s > top.score { top = Alignment(offset: o, score: s) }
            } }
            best = top
        }
        return best
    }

    private static func score(_ o: SIMD2<Int32>, _ earlier: AlignmentPlate, _ later: AlignmentPlate, _ stride: Int) -> Float {
        let w = Int32(later.width), h = Int32(later.height)
        func share(_ points: [AlignmentPlate.Sample], tolerance: Int) -> Float {
            guard !points.isEmpty else { return 0 }
            var hits = 0, seen = 0, n = 0
            later.pixels.withUnsafeBufferPointer { px in points.withUnsafeBufferPointer { pts in
                while n < pts.count {
                    let p = pts[n]
                    n += stride
                    seen += 1
                    let x = p.x + o.x, y = p.y + o.y
                    guard x >= 0, y >= 0, x < w, y < h else { continue }
                    let c = px[Int(y &* w &+ x)]
                    if c.distance(to: p.color) <= tolerance { hits += 1 } else if c.distance(to: later.background) <= 16 { hits -= 1 }
                }
            } }
            return Float(hits) / Float(seen)
        }
        return share(earlier.lines, tolerance: 110) * 0.6 + share(earlier.flats, tolerance: 36) * 0.4
    }
}
