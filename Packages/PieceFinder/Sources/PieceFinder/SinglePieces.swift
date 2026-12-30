import BrickParts
import Foundation
import simd

/// Whatever differs clearly from the table and hangs together: a piece that lies on its own, or a heap of them. In pixels of a small picture,
/// counted from its middle.
struct Patch: Sendable {
    let corner: SIMD2<Int32>, width: Int, height: Int
    /// What it covers, together with all holes and reflections in it.
    let isIn: [Bool]
    let area: Float, middle: SIMD2<Float>
    /// Which way it is longest, and how far it spreads along and across.
    let turn: Float, long: Float, wide: Float
    /// Its area up to where its edge really is: halfway between what it looks like inside and just outside.
    var full: Float
    /// Its usual colour, in doublings of brightness next to the table.
    var tone = SIMD3<Float>.zero

    init?(corner: SIMD2<Int32>, width: Int, height: Int, isIn: [Bool]) {
        var n: Float = 0, sum = SIMD2<Float>.zero, squares = SIMD3<Float>.zero
        for y in 0..<height { for x in 0..<width where isIn[y * width + x] {
            let p = SIMD2(Float(x), Float(y)) + 0.5
            n += 1; sum += p; squares += SIMD3(p.x * p.x, p.x * p.y, p.y * p.y)
        } }
        guard n > 20 else { return nil }
        let m = sum / n, xx = squares.x / n - m.x * m.x, xy = squares.y / n - m.x * m.y, yy = squares.z / n - m.y * m.y
        let mean = (xx + yy) / 2, off = ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        self.corner = corner; self.width = width; self.height = height; self.isIn = isIn
        area = n; full = n; middle = m + SIMD2<Float>(corner)
        turn = 0.5 * atan2(2 * xy, xx - yy); long = max(0.1, mean + off).squareRoot(); wide = max(0.1, mean - off).squareRoot()
    }

    /// How slender it is and how much of its spread it fills, whatever its size.
    var form: SIMD2<Float> { SIMD2(log(long / wide), log(area / (long * wide))) }

    /// What the two have in common if they are laid over each other in the same size, as a share of what they cover together.
    func likeness(_ o: Patch) -> Float {
        let k = (o.area / area).squareRoot(), start = SIMD2<Float>(corner) + 0.5 - middle, shift = o.middle - SIMD2<Float>(o.corner)
        var both: Float = 0
        for y in 0..<height { for x in 0..<width where isIn[y * width + x] {
            let q = (SIMD2(Float(x), Float(y)) + start) * k + shift, a = Int(q.x), b = Int(q.y)
            if q.x >= 0, q.y >= 0, a < o.width, b < o.height, o.isIn[b * o.width + a] { both += 1 }
        } }
        return both / (2 * area - both)
    }
}

extension Photo {
    /// Whether nothing but the plain table is in sight. What only reaches in from outside, like the leg of a tripod, does not count.
    public var isBare: Bool {
        var small = self
        while small.width > 1200 { small = small.halved() }
        return TableScene(small, cell: 12).areas(over: 0.45).allSatisfy { $0.isCut && $0.places.count < small.width * small.height / 20 }
    }
}

extension TableScene {
    /// Everything that is darker or more colourful than the table by at least `limit`: where it is, from where to where that reaches, and whether
    /// the border of the picture cuts it off. Crumbs do not count.
    fileprivate func areas(over limit: Float) -> [(places: [Int], low: SIMD2<Int>, high: SIMD2<Int>, isCut: Bool)] {
        let w = width, h = height
        var isDone = (0..<(w * h)).map { 1 - color($0).min() <= limit }, out: [(places: [Int], low: SIMD2<Int>, high: SIMD2<Int>, isCut: Bool)] = []
        for seed in 0..<(w * h) where !isDone[seed] {
            var all = [seed], head = 0, low = SIMD2(seed % w, seed / w), high = low
            isDone[seed] = true
            while head < all.count {
                let i = all[head], x = i % w, y = i / w
                head += 1
                low = SIMD2(min(low.x, x), min(low.y, y)); high = SIMD2(max(high.x, x), max(high.y, y))
                for (a, b) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where a >= 0 && b >= 0 && a < w && b < h && !isDone[b * w + a] { isDone[b * w + a] = true; all.append(b * w + a) }
            }
            if all.count > 60 { out.append((all, low, high, low.x == 0 || low.y == 0 || high.x == w - 1 || high.y == h - 1)) }
        }
        return out
    }

    /// Pieces that lie on their own, together with some small heaps.
    func patches(over limit: Float) -> [Patch] {
        areas(over: limit).compactMap { a in a.isCut || max(a.high.x - a.low.x, a.high.y - a.low.y) > 260 ? nil : patch(a.places, a.low, a.high, limit) }
    }

    private func patch(_ all: [Int], _ low: SIMD2<Int>, _ high: SIMD2<Int>, _ limit: Float) -> Patch? {
        func dark(_ i: Int) -> Float { 1 - color(i).min() }
        // With some room around it.
        let room = 5, w = high.x - low.x + 1 + 2 * room, h = high.y - low.y + 1 + 2 * room, x0 = low.x - room, y0 = low.y - room
        var isIn = [Bool](repeating: false, count: w * h), isOut = isIn, stack = [0]
        for i in all { isIn[(i / width - y0) * w + i % width - x0] = true }
        // Whatever cannot be reached from outside belongs to it.
        isOut[0] = true
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            for (a, b) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where a >= 0 && b >= 0 && a < w && b < h && !isOut[b * w + a] && !isIn[b * w + a] { isOut[b * w + a] = true; stack.append(b * w + a) }
        }
        guard var p = Patch(corner: SIMD2(Int32(x0 - width / 2), Int32(y0 - height / 2)), width: w, height: h, isIn: isOut.map(!)) else { return nil }
        func median(_ v: [Float]) -> Float { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        let tones = all.map { let c = color($0); return SIMD3(Self.tone(c.x), Self.tone(c.y), Self.tone(c.z)) }
        p.tone = SIMD3(median(tones.map(\.x)), median(tones.map(\.y)), median(tones.map(\.z)))
        // How many steps away from it each place is.
        var away = isOut.map { $0 ? 99 : 0 }, rim: Float = 0
        for y in 1..<h { for x in 1..<w { let i = y * w + x; away[i] = min(away[i], away[i - 1] + 1, away[i - w] + 1) } }
        for y in (0..<(h - 1)).reversed() { for x in (0..<(w - 1)).reversed() { let i = y * w + x; away[i] = min(away[i], away[i + 1] + 1, away[i + w] + 1) } }
        var around: [Float] = []
        for y in 0..<h { for x in 0..<w {
            let d = away[y * w + x], a = x + x0, b = y + y0
            // A slanted rim touches more pixels than it is long.
            if d == 1 { rim += 0.8 }
            if d == 4, a >= 0, b >= 0, a < width, b < height { around.append(dark(b * width + a)) }
        } }
        let inside = median(all.map(dark)), outside = median(around)
        p.full = p.area + rim * max(-1, min(2, (limit - (inside + outside) / 2) / max(0.1, inside - outside) * Self.blur))
        return p
    }

    /// Pixels between what is clearly inside and clearly outside.
    private static let blur: Float = 1.8
}

extension Finder {
    /// A part that a patch looks like, and the height of the camera at which it has the right size for that.
    struct Vote: Sendable {
        let spot: Int, part: Int, pose: Int, distance: Float, likeness: Float
        /// The direction in which its middle is seen, as a tangent, and how far it is turned.
        let way: SIMD2<Float>, yaw: Float
    }

    /// Where the camera may stand, how well single pieces fit then, and which parts those are.
    struct Standing: Sendable { var camera: TableCamera, fit: Float, seen: Set<Int> }

    /// Any height will do to draw what is only compared by its form.
    private static let nominal: Float = 330

    /// What a part covers when it lies on that side with its middle at `q`. None of the lines on it matter here.
    private func outline(of k: Int, _ pose: Int, yaw: Float = 0, at q: SIMD2<Float> = .zero, focal: Float) -> Patch? {
        let shape = parts[k].shape!, p = shape.poses[pose], camera = Overhead(focal: focal, distance: Self.nominal), at = camera.place(q, height: p.height)
        let turn = simd_float3x3(simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) * p.turn)
        var points = shape.corners.map { c in let r = turn * c + at, s = camera(r); return SIMD3(s.x, s.y, r.z) }, low = SIMD3<Float>(repeating: .infinity), high = -low
        for c in points { low = simd_min(low, c); high = simd_max(high, c) }
        low = low.rounded(.down) - 3; high = high.rounded(.up) + 3
        let w = Int(high.x - low.x), h = Int(high.y - low.y)
        guard w > 6, h > 6, w < 2400, h < 2400 else { return nil }
        for i in points.indices { points[i].x -= low.x; points[i].y -= low.y }
        var raster = Raster(width: w, height: h)
        raster.draw(points)
        return Patch(corner: SIMD2(Int32(low.x), Int32(low.y)), width: w, height: h, isIn: raster.triangle.map { $0 >= 0 })
    }

    /// Compares every piece that lies on its own with all parts of the set, in every way they can lie. Their real size is known, so that each
    /// likeness tells how high the camera is.
    func votes(in photo: Photo, isFlash: Bool, focal: Float) -> [Vote] {
        // Form and size show just as well in a small picture.
        var small = photo
        while small.width > 1200 { small = small.halved() }
        let focal = focal * Float(small.width) / Float(photo.width), scene = TableScene(small, cell: 12), swatches = plastics[isFlash ? .flash : .room]!.swatches(in: light(in: photo, isFlash: isFlash))
        // A shadow has a soft border and a piece a sharp one, so that one of several limits is right for almost every piece.
        let limits: [Float] = [0.35, 0.45, 0.55, 0.65, 0.75, 0.82, 0.88], patches = Parallel.map(limits.count) { scene.patches(over: limits[$0]) }.flatMap { $0 }
        var middles: [SIMD2<Float>] = []
        let spots = patches.map { p -> Int in
            if let i = middles.firstIndex(where: { simd_distance($0, p.middle) < 6 }) { return i }
            middles.append(p.middle)
            return middles.count - 1
        }
        let sides = parts.indices.flatMap { k in (parts[k].shape?.poses ?? []).indices.filter { parts[k].shape!.poses[$0].chance > 0.1 }.map { (part: k, pose: $0) } }
        let outlines = Parallel.map(sides.count) { outline(of: sides[$0].part, sides[$0].pose, focal: focal) }
        return Parallel.map(patches.count) { n -> [Vote] in
            let p = patches[n], chances = swatches.map { ($0.color, $0.swatch.chance(p.tone)) }, most = chances.map(\.1).max() ?? 0
            let colors = Set(chances.filter { $0.1 > 0.1 * most }.map(\.0))
            let similar = sides.indices.compactMap { i -> (Int, Float)? in
                guard colors.contains(parts[sides[i].part].color), let o = outlines[i] else { return nil }
                let d = abs(o.form - p.form)
                return d.x < 0.35 && d.y < 0.2 ? (i, d.x + d.y) : nil
            }.sorted { $0.1 < $1.1 }.prefix(16)
            return similar.compactMap { i, _ in
                let (k, pose) = sides[i], z = parts[k].shape!.poses[pose].height
                // Long ones can only lie one way or the other, round ones have to be tried all around. Pictures have y pointing down.
                let yaws = (p.form.x > 0.25 ? [0, .pi] : (0..<16).map { Float($0) * .pi / 8 }).map { outlines[i]!.turn - p.turn + $0 }
                let tried = yaws.compactMap { yaw in outline(of: k, pose, yaw: yaw, at: p.middle, focal: focal).map { (yaw, $0, p.likeness($0)) } }
                guard let (yaw, o, likeness) = tried.max(by: { $0.2 < $1.2 }), likeness > 0.8 else { return nil }
                let size = (o.area / p.full).squareRoot()
                return Vote(spot: spots[n], part: k, pose: pose, distance: z + (Self.nominal - z) * size, likeness: likeness, way: (p.middle - (o.middle - p.middle) / size) / focal, yaw: yaw)
            }
        }.flatMap { $0 }
    }

    /// The heights that most single pieces agree on, the likeliest first. Those of the parts `expected` count more.
    func heights(by votes: [Vote], expected: Set<Int>?) -> [Float] {
        let step: Float = 0.006, width: Float = 0.015, all = (0..<200).map { 190 * exp(Float($0) * step) }
        var sums = [Float](repeating: 0, count: all.count)
        for own in Dictionary(grouping: votes, by: \.spot).values {
            // Every piece has one vote, which it shares out if it could be parts of different sizes.
            var v = [Float](repeating: 0, count: all.count)
            for o in own {
                let weight = (o.likeness - 0.8) * 5 * (expected?.contains(parts[o.part].id) == false ? 0.6 : 1)
                for i in v.indices { let d = log(o.distance / all[i]) / width; v[i] = max(v[i], weight * exp(-d * d / 2)) }
            }
            let share = 1 / max(1, v.reduce(0, +) * step / (width * 2.5))
            for i in v.indices { sums[i] += v[i] * share }
        }
        var out: [Int] = []
        for i in sums.indices.sorted(by: { sums[$0] > sums[$1] }) where sums[i] > 0.5 && out.count < 3 && !out.contains(where: { abs($0 - i) < 9 }) { out.append(i) }
        return out.map { all[$0] }
    }

    /// Lays all single pieces over the picture at once, as they would look from about there, and finds out from where they fit best.
    func standing(_ votes: [Vote], in photo: Photo, from start: TableCamera) -> Standing {
        var out = Standing(camera: start, fit: 0, seen: [])
        for reach in [Float(0.08), 0.05, 0.05] {
            let c = out.camera, near = votes.filter { abs(log($0.distance / c.distance)) < reach && $0.likeness > 0.84 }
            let best = Dictionary(grouping: near, by: \.spot).values.compactMap { $0.max { $0.likeness < $1.likeness } }
            guard best.count >= 3 else { return out }
            let scene = SearchScene(photo, camera: c), anchors = best.map { v -> Anchor in
                let d = c.straighten.act(SIMD3(v.way.x, v.way.y, 1))
                return Anchor(shape: parts[v.part].shape!, pose: v.pose, at: SIMD2(d.x, d.y) / d.z * scene.overhead.focal, yaw: v.yaw)
            }
            guard let a = scene.adjusted(anchors, from: SearchScene.Trial(distance: c.distance, lean: .zero), isGuess: true) else { return out }
            out = Standing(camera: scene.camera(for: a.trial), fit: a.fits.reduce(0) { $0 + max(0, $1 - 0.5) }, seen: Set(best.indices.filter { a.fits[$0] > 0.55 }.map { best[$0].part }))
        }
        return out
    }
}
