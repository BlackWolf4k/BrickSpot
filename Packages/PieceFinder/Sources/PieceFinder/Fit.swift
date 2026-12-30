import Foundation
import simd

/// A piece laid over the photo as exactly as possible.
struct Fit: Sendable {
    let pose: Int
    var placement: Placement
    /// Tilted by so many radians, and raised by so many millimetres, compared with lying on the table.
    var tilt: SIMD2<Float>, rise: Float
    var view: PieceView
    var marks: Marks

    /// What speaks for and against the piece being there.
    struct Marks: Sendable {
        /// Share of the outline, and of the lines inside, that can be seen in the photo.
        var outline: Float = 0, inner: Float = 0
        /// Lines in the photo that the piece does not have, per millimetre of its outline.
        var stray: Float = 0
        /// Average evidence of the pixels' colour.
        var color: Float = 0
        /// Sum of it all, and the most this piece could reach.
        var total: Float = 0, best: Float = 1
        var share: Float { total / best }
    }
}

extension SearchScene {
    /// Clearest line within reach of a point, along the normal; the distance to it, and how clear it is.
    @inline(__always)
    func line(near p: SIMD2<Float>, _ n: SIMD2<Float>, reach: Int) -> (distance: Float, clarity: Float) {
        var best: Float = 0, clarity: Float = 0, distance: Float = 0
        let w = width, h = height, room = Float(reach) + 1
        for k in -reach...reach {
            let d = Float(k), q = p + n * d, x = Int(q.x), y = Int(q.y)
            guard q.x >= 0, q.y >= 0, x < w, y < h else { continue }
            let i = y * w + x, v = edges.lines[i]
            guard v > 0 else { continue }
            let along = abs(simd_dot(edges.direction[i], n))
            guard along > 0.8 else { continue }
            let s = v * (1 - (d / room) * (d / room)) * (along - 0.8) * 5
            if s > best { best = s; clarity = v * min(1, (along - 0.8) * 8); distance = d }
        }
        guard best > 0 else { return (0, 0) }
        // The crest usually lies between two pixels.
        let q = p + n * distance, before = strength(q - n), here = strength(q), after = strength(q + n), bend = before - 2 * here + after
        if bend < 0 { distance += max(-0.7, min(0.7, 0.5 * (before - after) / bend)) }
        return (distance, clarity)
    }

    /// Change of brightness between pixels.
    @inline(__always)
    private func strength(_ q: SIMD2<Float>) -> Float {
        let x = q.x - 0.5, y = q.y - 0.5
        guard x >= 0, y >= 0, x < Float(width - 1), y < Float(height - 1) else { return 0 }
        let i = Int(x), j = Int(y), fx = x - Float(i), fy = y - Float(j), k = j * width + i, s = edges.strength
        return (s[k] * (1 - fx) + s[k + 1] * fx) * (1 - fy) + (s[k + width] * (1 - fx) + s[k + width + 1] * fx) * fy
    }

    /// Slides the piece from a first guess to where its lines meet those of the photo.
    func fit(_ shape: Shape, _ guess: Guess, evidence: Evidence) -> Fit? {
        let pose = shape.poses[guess.pose]
        var place = overhead.place(guess.at - center), yaw = guess.angle, tilt = SIMD2<Float>.zero, rise: Float = 0
        func placement() -> Placement {
            let turn = simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) * pose.turn, size = simd_length(tilt)
            let lean = size > 1e-5 ? simd_quatf(angle: size, axis: SIMD3(tilt.x, tilt.y, 0) / size) : simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
            return Placement(turn: lean * turn, at: SIMD3(place.x, place.y, pose.height + rise))
        }
        /// Moves the piece in x and y and turns it; when free, also lifts and tilts it, unless that turns out to change next to nothing. Each time,
        /// its lines may be so many pixels off.
        func adjust(_ v: PieceView, reaches: [Int], free isFree: Bool) -> Bool {
            var points = v.outline, weights = [Float](repeating: 1, count: points.count)
            for p in v.inner where p.strength > 0.3 { points.append(p); weights.append(0.35 * p.strength) }
            let drawn = points
            // Move the drawn points along with the piece instead of drawing it anew each time, which takes much longer.
            var spots = points.map { overhead.place($0.at, height: $0.height) }
            /// How many pixels the lines have moved on average.
            func shift() -> Float { drawn.indices.reduce(0) { $0 + abs(simd_dot(overhead(spots[$1]) - drawn[$1].at, drawn[$1].normal)) } / Float(max(1, drawn.count)) }
            for (round, reach) in reaches.enumerated() {
                let middle = SIMD3(place.x, place.y, pose.height + rise)
                var a = [Float](repeating: 0, count: 36), b = [Float](repeating: 0, count: 6)
                // To come near, every other point will do.
                let step = points.count > 100 && round < reaches.count - 2 ? 2 : 1
                for k in stride(from: round % step, to: points.count, by: step) {
                    let p = points[k], s = spots[k], q = overhead(s), m = line(near: q + center, p.normal, reach: reach)
                    guard m.clarity > 0 else { continue }
                    let near = m.distance / (Float(reach) + 1), weight = weights[k] * m.clarity * max(0, 1 - near * near) * Float(step)
                    let zoom = overhead.focal / (overhead.distance - s.z), r = s - middle
                    // How the point moves along its normal for a small change of each kind.
                    func along(_ d: SIMD3<Float>) -> Float { simd_dot(p.normal, SIMD2(d.x, -d.y) * zoom + q / (overhead.distance - s.z) * d.z) }
                    let j = [along(SIMD3(1, 0, 0)), along(SIMD3(0, 1, 0)), along(SIMD3(0, 0, 1)), along(SIMD3(0, -r.z, r.y)), along(SIMD3(r.z, 0, -r.x)), along(SIMD3(-r.y, r.x, 0))]
                    for y in 0..<6 { b[y] += weight * j[y] * m.distance; for x in 0..<6 { a[y * 6 + x] += weight * j[y] * j[x] } }
                }
                let hold: [Float] = isFree ? [0.05, 0.05, 1.2, 2000, 2000, 0.5] : [0.05, 0.05, 1e7, 1e7, 1e7, 0.5], now: [Float] = [0, 0, rise, tilt.x, tilt.y, 0]
                for y in 0..<6 { a[y * 6 + y] += hold[y]; b[y] -= hold[y] * now[y] }
                guard let d = Self.solve(a, b) else { return false }
                let spin = SIMD3(d[3], d[4], d[5]), turn = simd_quatf(angle: max(1e-7, simd_length(spin)), axis: simd_normalize(spin + SIMD3(0, 0, 1e-9)))
                place.x += d[0]; place.y += d[1]; rise += d[2]; tilt += SIMD2(d[3], d[4]); yaw += d[5]
                let moved = SIMD3(place.x, place.y, pose.height + rise)
                for k in spots.indices { spots[k] = turn.act(spots[k] - middle) + moved }
                // Counter-clockwise on the table; y points down in the picture.
                let c = cos(d[5]), n = sin(d[5])
                for k in points.indices { let o = points[k].normal; points[k].normal = SIMD2(o.x * c + o.y * n, o.y * c - o.x * n) }
                if isFree, round == 1, shift() < 0.3 { return false }
            }
            return !isFree || shift() > 0.5
        }
        // Lying flat on the table, as most pieces do.
        guard let start = PieceView(shape, placement(), overhead, margin: 4, pose: guess.pose), adjust(start, reaches: [7, 7, 5, 5, 3, 3], free: false) else { return nil }
        guard let view = PieceView(shape, placement(), overhead, margin: 6, pose: guess.pose) else { return nil }
        let flat = Fit(pose: guess.pose, placement: placement(), tilt: .zero, rise: 0, view: view, marks: marks(view, evidence))
        guard flat.marks.outline < 0.9, flat.marks.share > Self.least(shape) else { return flat }
        // Otherwise it may lean on another piece.
        guard adjust(view, reaches: [5, 5, 4, 4, 3, 3], free: true) else { return flat }
        // Nothing can sink into the table.
        let turn = placement().turn, lowest = shape.corners.reduce(Float.infinity) { min($0, turn.act($1).z) } + pose.height + rise
        if lowest < 0 { rise -= lowest }
        guard rise < 45, simd_length(tilt) < 0.7, let raised = PieceView(shape, placement(), overhead, margin: 6) else { return flat }
        let leaning = Fit(pose: guess.pose, placement: placement(), tilt: tilt, rise: rise, view: raised, marks: marks(raised, evidence))
        // So much freedom always finds something, so it has to be clearly better.
        return leaning.marks.total > flat.marks.total + 10 + 0.06 * flat.marks.best ? leaning : flat
    }

    /// Symmetric equations with six unknowns.
    static func solve(_ m: [Float], _ v: [Float]) -> [Float]? {
        var a = m, b = v
        for k in 0..<6 {
            guard abs(a[k * 6 + k]) > 1e-9 else { return nil }
            for i in (k + 1)..<6 {
                let f = a[i * 6 + k] / a[k * 6 + k]
                if f != 0 { for j in k..<6 { a[i * 6 + j] -= f * a[k * 6 + j] }; b[i] -= f * b[k] }
            }
        }
        for k in (0..<6).reversed() { var s = b[k]; for j in (k + 1)..<6 { s -= a[k * 6 + j] * b[j] }; b[k] = s / a[k * 6 + k] }
        return b.allSatisfy(\.isFinite) ? b : nil
    }

    /// The share of what a piece could reach below which nothing speaks for it.
    private static func least(_ shape: Shape) -> Float { shape.isClear ? 0.1 : 0.15 }

    /// Weighs everything the photo says about the piece being exactly there.
    func marks(_ v: PieceView, _ evidence: Evidence) -> Fit.Marks {
        var m = Fit.Marks(), total: Float = 0, best: Float = 0
        let millimetre = 1 / overhead.scale, w = v.width, h = v.height
        var seen: Float = 0
        for p in v.outline {
            let c = line(near: p.at + center, p.normal, reach: 2).clarity
            seen += c
            total += (min(1, c / 0.6) * 3 - 1.5) * millimetre * p.length; best += 1.5 * millimetre * p.length
        }
        m.outline = seen / Float(max(1, v.outline.count))
        var inside: Float = 0, sum: Float = 0
        for p in v.inner where p.strength > 0.3 {
            let c = line(near: p.at + center, p.normal, reach: 2).clarity
            inside += c * p.strength; sum += p.strength
            total += (min(1, c / 0.4) * 1.1 - 0.35) * p.strength * millimetre * p.length; best += 0.75 * p.strength * millimetre * p.length
        }
        m.inner = sum > 0 ? inside / sum : 1
        // Lines the piece does not have, and its colour.
        var stray: Float = 0, color: Float = 0, area = 0
        for y in 4..<(h - 4) { for x in 4..<(w - 4) where v.triangles[y * w + x] >= 0 {
            let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) + v.corner + center, i = Int(q.y) * width + Int(q.x)
            guard q.x >= 0, q.y >= 0, Int(q.x) < width, Int(q.y) < height else { continue }
            area += 1
            color += max(-2.5, min(1, evidence[i]))
            guard strays[i] > 0.25 else { continue }
            var isKnown = false
            search: for b in -3...3 { for a in -3...3 where v.marks[(y + b) * w + x + a] != 0 { isKnown = true; break search } }
            if !isKnown { stray += strays[i] * v.weight(ofStray: y * w + x) }
        } }
        m.color = color / Float(max(1, area))
        m.stray = stray / Float(max(1, v.outline.count))
        total -= stray * 0.9 * millimetre
        total += color * 0.15 * millimetre * millimetre; best += Float(area) * 0.15 * millimetre * millimetre
        m.total = total; m.best = best
        return m
    }

    /// Lays the piece over the places where it may be, as exactly as it can, those with the most in common with the photo first; if `cells` of a
    /// `Glance` are given, only around those. There are several fits for most places, and the first of them is not always the right one.
    func search(_ shape: Shape, evidence: Evidence, near cells: [Bool]? = nil, tries most: Int = .max) -> [Fit] {
        let tiles = cells.map { tiles(touching: $0, shape) }
        // Fewer tries are enough for large pieces, which do not hide among others. Small ones look like many things at first sight, and are quick to lay.
        let guesses = scan(shape, colors: evidence.map, tiles: tiles, limit: min(most, shape.radius < 14 ? 480 : shape.radius < 30 ? 240 : shape.radius < 45 ? 150 : 70, (tiles?.count ?? .max / 6) * 6))
        let fits = Parallel.map(guesses.count) { fit(shape, guesses[$0], evidence: evidence) }.compactMap { $0 }
        return fits.filter { $0.marks.share > Self.least(shape) }.sorted { $0.marks.total > $1.marks.total }
    }
}

extension [Fit] {
    /// The first of each place: those that share no more than this with one before them.
    func apart(_ most: Float) -> [Fit] {
        var out: [Fit] = []
        for f in self where !out.contains(where: { $0.view.overlap(f.view) > most }) { out.append(f) }
        return out
    }
}

extension PieceView {
    /// Shared area of two views, as a share of the smaller one.
    func overlap(_ o: PieceView) -> Float {
        let x0 = max(Int(corner.x), Int(o.corner.x)), y0 = max(Int(corner.y), Int(o.corner.y)), x1 = min(Int(corner.x) + width, Int(o.corner.x) + o.width), y1 = min(Int(corner.y) + height, Int(o.corner.y) + o.height)
        guard x0 < x1, y0 < y1 else { return 0 }
        var both = 0
        for y in stride(from: y0, to: y1, by: 2) { for x in stride(from: x0, to: x1, by: 2) where triangles[(y - Int(corner.y)) * width + x - Int(corner.x)] >= 0 && o.triangles[(y - Int(o.corner.y)) * o.width + x - Int(o.corner.x)] >= 0 { both += 1 } }
        return Float(both * 4) / Float(max(1, min(area, o.area)))
    }

    var area: Int { triangles.reduce(0) { $0 + ($1 >= 0 ? 1 : 0) } }
}
