import BrickParts
import Foundation
import simd

extension Rotation {
    /// Turns a point of the part into the axes of the model.
    @inline(__always) func callAsFunction(_ p: SIMD3<Float>) -> SIMD3<Float> {
        var out = SIMD3<Float>.zero
        out[target[0]] = p.x * sign[0]; out[target[1]] = p.y * sign[1]; out[target[2]] = p.z * sign[2]
        return out
    }

    var matrix: simd_float3x3 { simd_float3x3(self(SIMD3(1, 0, 0)), self(SIMD3(0, 1, 0)), self(SIMD3(0, 0, 1))) }
}

/// A part turned one way, as the camera of a drawing sees it: the lines that show, as points on the part itself.
struct PartSight: Sendable {
    /// All places are millimetres along the axes of the model, counted from the middle of the part's box.
    struct Sample: Sendable {
        var at: SIMD3<Float>, along: SIMD3<Float>
        /// How much of a line it stands for, in millimetres.
        var length: Float
        /// Part of the outline, where something farther away or nothing at all begins.
        var isOutline: Bool
    }

    /// A point well inside a visible side.
    struct Inside: Sendable { var at: SIMD3<Float>, kind: UInt8 }

    let turn: Rotation
    /// A few points spread over the visible sides.
    let inside: [Inside]
    /// What each triangle of the shape shows from here, as in `PartView.Kind`.
    let kinds: [UInt8]
    /// Every visible line in small steps.
    let samples: [Sample]
    /// Fewer of them, spread evenly, to look for the part with.
    let sparse: [Sample]
    /// Half the size of the part's box.
    let half: SIMD3<Float>
    /// Middle of the part's box in the part's own axes, before turning.
    let middle: SIMD3<Float>
    /// The underside can be seen.
    let showsUnderside: Bool
    /// Area on the page in square millimetres, seen from far away.
    let area: Float

    private static let step: Float = 0.45, density: Float = 6.4

    init(_ mesh: Mesh, turn: Rotation, camera: DrawingCamera) {
        self.turn = turn
        let (low, high) = mesh.bounds, middle = (low + high) / 2, m = turn.matrix, d = camera.toViewer
        self.middle = middle
        half = simd_abs(m * ((high - low) / 2))
        // Up in the part's own axes tells which side is shown.
        showsUnderside = simd_dot(m * SIMD3(0, 0, 1), d) < 0
        // Drawn twice as large as in the manual, looking along the axis of the camera.
        let k = Self.density / simd_length(SIMD2(camera.axes[0].x, camera.axes[1].x)), axes = camera.axes * k
        func image(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = axes * p; return SIMD3(q.x, q.y, simd_dot(p, d)) }
        let corners = mesh.corners.map { image(m * ($0 - middle)) }
        var x0 = Float.infinity, y0 = x0, x1 = -x0, y1 = -x0
        for q in corners { x0 = min(x0, q.x); y0 = min(y0, q.y); x1 = max(x1, q.x); y1 = max(y1, q.y) }
        let origin = SIMD2(x0 - 4, y0 - 4), w = Int(x1 - x0) + 9, h = Int(y1 - y0) + 9
        var raster = Raster(width: w, height: h)
        raster.draw(corners.map { SIMD3($0.x - origin.x, $0.y - origin.y, $0.z) })
        let near = raster.nearness, front = raster.triangle

        var all: [Sample] = [], isTaken = [Bool](repeating: false, count: w * h)
        // How far away the farthest thing next to a point is, and whether something ends there.
        func around(_ x: Int, _ y: Int) -> (farthest: Float, nearest: Float) {
            var f = Float.infinity, n = -Float.infinity
            for yy in y - 1...y + 1 { for xx in x - 1...x + 1 { let v = near[yy * w + xx]; f = min(f, v); n = max(n, v) } }
            return (f, n)
        }
        var seen = Set<SIMD4<Int32>>()
        for e in 0..<(mesh.edges.count / 2) {
            let a = m * (mesh.edges[2 * e] - middle), b = m * (mesh.edges[2 * e + 1] - middle), length = simd_distance(a, b)
            guard length > 1e-3 else { continue }
            let along = (b - a) / length, n = max(1, Int((length / Self.step).rounded())), share = length / Float(n)
            for i in 0..<n {
                let p = a + (b - a) * ((Float(i) + 0.5) / Float(n)), q = image(p), x = Int(q.x - origin.x), y = Int(q.y - origin.y)
                guard x > 1, y > 1, x < w - 2, y < h - 2 else { continue }
                let (farthest, _) = around(x, y)
                guard q.z > farthest - 0.25 else { continue }
                // Lines that two shapes share are listed twice.
                guard seen.insert(SIMD4<Int32>(SIMD4(p, abs(along.x) + 2 * abs(along.y)) * 5, rounding: .toNearestOrAwayFromZero)).inserted else { continue }
                all.append(Sample(at: p, along: along, length: share, isOutline: farthest < q.z - 1.5))
                for yy in y - 1...y + 1 { for xx in x - 1...x + 1 { isTaken[yy * w + xx] = true } }
            }
        }
        // Where round things end there is no edge, only an outline that depends on where one looks from.
        var isEnd = [Bool](repeating: false, count: w * h)
        for y in 2..<(h - 2) { for x in 2..<(w - 2) {
            let i = y * w + x
            guard front[i] >= 0 else { continue }
            for j in [i - 1, i + 1, i - w, i + w] where front[j] < 0 || near[i] - near[j] > 1.5 { isEnd[i] = true; break }
        } }
        // From a pixel back to the part.
        let r0 = SIMD3(axes[0].x, axes[1].x, axes[2].x), r1 = SIMD3(axes[0].y, axes[1].y, axes[2].y)
        let g = simd_float2x2(SIMD2(simd_dot(r0, r0), simd_dot(r0, r1)), SIMD2(simd_dot(r0, r1), simd_dot(r1, r1))).inverse
        // The point of the plane through the middle that faces the viewer; moved towards the viewer as far as the surface is, it lies on the part.
        func lift(_ q: SIMD2<Float>) -> SIMD3<Float> { let c = g * q; return r0 * c.x + r1 * c.y }
        for y in 3..<(h - 3) { for x in 3..<(w - 3) where isEnd[y * w + x] && !isTaken[y * w + x] {
            let i = y * w + x
            var mean = SIMD2<Float>.zero, xx: Float = 0, xy: Float = 0, yy: Float = 0, n: Float = 0
            for v in y - 3...y + 3 { for u in x - 3...x + 3 where isEnd[v * w + u] && abs(near[v * w + u] - near[i]) < 3 { mean += SIMD2(Float(u), Float(v)); n += 1 } }
            guard n >= 3 else { continue }
            mean /= n
            for v in y - 3...y + 3 { for u in x - 3...x + 3 where isEnd[v * w + u] && abs(near[v * w + u] - near[i]) < 3 { let e = SIMD2(Float(u), Float(v)) - mean; xx += e.x * e.x; xy += e.x * e.y; yy += e.y * e.y } }
            let t = 0.5 * atan2(2 * xy, xx - yy), line = SIMD2(cos(t), sin(t)), page = SIMD2(Float(x) + 0.5, Float(y) + 0.5) + origin
            let at = lift(page) + d * near[i]
            all.append(Sample(at: at, along: simd_normalize(lift(line)), length: 1 / Self.density, isOutline: true))
        } }
        // Level, leaning left and leaning right are drawn in shades of their own.
        let kinds = (0..<mesh.triangleCount).map { t -> UInt8 in
            let a = mesh.corners[3 * t], n = m * simd_cross(mesh.corners[3 * t + 1] - a, mesh.corners[3 * t + 2] - a), size = simd_length(n)
            guard size > 0 else { return PartView.Kind.slanted }
            var unit = n / size
            if simd_dot(unit, d) < 0 { unit = -unit }
            let isStraight = simd_reduce_max(simd_abs(unit)) > 0.9995
            if mesh.roles[t] == .stud { return isStraight ? PartView.Kind.cap : PartView.Kind.stem }
            guard isStraight else { return PartView.Kind.slanted }
            let q = camera.axes * unit.rounded(.toNearestOrAwayFromZero)
            return abs(q.x) < 0.01 ? PartView.Kind.top : q.x < 0 ? PartView.Kind.left : PartView.Kind.right
        }
        self.kinds = kinds
        // Away from every border by about a pixel and a half of a drawing, if the part is large enough for that.
        let shown = front.map { $0 < 0 ? UInt8(0) : kinds[Int($0)] }
        var points: [Inside] = []
        for margin in [3, 1] where points.count < 24 {
            points = []
            for y in stride(from: margin, to: h - margin, by: 2) { for x in stride(from: margin, to: w - margin, by: 2) {
                let i = y * w + x, k = shown[i]
                guard k != 0, k != PartView.Kind.stem, shown[i - margin] == k, shown[i + margin] == k, shown[i - margin * w] == k, shown[i + margin * w] == k else { continue }
                points.append(Inside(at: lift(SIMD2(Float(x) + 0.5, Float(y) + 0.5) + origin) + d * near[i], kind: k))
            } }
        }
        // Every so many, which spreads them well because the rows are not a multiple of that.
        let every = Double(points.count) / 40
        inside = points.count <= 40 ? points : (0..<40).map { points[Int((Double($0) + 0.5) * every)] }
        // Bring everything to steps of about the same length.
        samples = Self.thinned(all, to: 1600)
        sparse = Self.thinned(all, to: 56)
        area = Float(front.lazy.filter { $0 >= 0 }.count) / (Self.density * Self.density)
    }

    /// Keeps about `count` samples, each standing for the same length of line.
    private static func thinned(_ all: [Sample], to count: Int) -> [Sample] {
        let total = all.reduce(0) { $0 + $1.length }
        guard total > 0 else { return [] }
        let step = max(step, total / Float(count))
        var out: [Sample] = [], sum: Float = step / 2
        for s in all { sum += s.length; if sum >= step { var t = s; t.length = step; out.append(t); sum -= step; if sum >= step { sum = 0 } } }
        return out
    }

    /// Whether two views show the same lines, as those of a symmetric part do.
    func isSame(as o: PartSight) -> Bool {
        guard simd_reduce_max(simd_abs(half - o.half)) < 0.05, abs(area - o.area) < 0.01 * area, showsUnderside == o.showsUnderside, abs(samples.count - o.samples.count) * 50 <= samples.count else { return false }
        // Nearly every line of one lies on a line of the other.
        let cells = Set(o.samples.flatMap { s -> [SIMD3<Int32>] in
            let c = SIMD3<Int32>(s.at / 0.8, rounding: .toNearestOrAwayFromZero)
            return [c, c &+ SIMD3(1, 0, 0), c &- SIMD3(1, 0, 0), c &+ SIMD3(0, 1, 0), c &- SIMD3(0, 1, 0), c &+ SIMD3(0, 0, 1), c &- SIMD3(0, 0, 1)]
        })
        let some = stride(from: 0, to: samples.count, by: max(1, samples.count / 150)).map { samples[$0].at }
        return some.count { !cells.contains(SIMD3<Int32>($0 / 0.8, rounding: .toNearestOrAwayFromZero)) } * 25 <= some.count
    }
}

/// All sides that parts can show, made when they are first needed.
final class SightStore: @unchecked Sendable {
    let meshes: [Mesh?]
    /// What to expect of each part's lines.
    let habits: [LineHabit]
    private let lock = NSLock()
    private var made: [Int: [PartSight]] = [:]

    init(_ meshes: [Mesh?], pictures: [PartPicture] = [], resolution: Float = 2) {
        self.meshes = meshes
        // The parts boxes show nearly everything standing upright.
        let camera = DrawingCamera(Camera(scale: 1, mirrored: false), center: .zero)
        habits = pictures.isEmpty ? meshes.map { _ in .usual } : Parallel.map(meshes.count) { i in
            guard let mesh = meshes[i] else { return .usual }
            let upright = Rotation.all.prefix(4).map { PartSight(mesh, turn: $0, camera: camera) }.filter { !$0.samples.isEmpty }
            return LineHabit(upright, picture: pictures[i], resolution: resolution) ?? .usual
        }
    }

    /// The different views of a part, the usual one first.
    func sights(of entry: Int, mirrored: Bool) -> [PartSight] {
        let key = entry * 2 + (mirrored ? 1 : 0)
        if let ready = lock.withLock({ made[key] }) { return ready }
        guard let mesh = meshes[entry] else { return [] }
        let camera = DrawingCamera(drawing: mirrored, center: .zero)
        var out: [PartSight] = []
        for r in Rotation.all {
            let s = PartSight(mesh, turn: r, camera: camera)
            if !s.samples.isEmpty, !out.contains(where: s.isSame) { out.append(s) }
        }
        return lock.withLock { if let other = made[key] { return other }; made[key] = out; return out }
    }
}

/// How well the exact shape of a part agrees with the way the manual draws it.
struct LineHabit: Sendable {
    /// Share of the shape's lines that are not drawn, and share of the drawn lines that the shape does not have.
    var missing: Float, stray: Float
    static let usual = LineHabit(missing: 0.18, stray: 0.06)

    /// Lays a part over its own picture in the parts box. Nothing if no side of it has the size of the picture.
    init?(_ sights: [PartSight], picture p: PartPicture, resolution: Float) {
        let map = LineMap(p.bitmap, overlay: [Bool](repeating: false, count: p.bitmap.pixels.count))
        let camera = DrawingCamera(Camera(scale: resolution, mirrored: false), center: .zero), size = SIMD2(Float(p.bitmap.width), Float(p.bitmap.height))
        var best: (share: Float, stray: Float)?
        for sight in sights {
            // The picture fits tightly around the part, which tells where it lies.
            var low = SIMD2<Float>(repeating: .infinity), high = -low
            for x in sight.samples { let q = camera.axes * x.at; low = simd_min(low, q); high = simd_max(high, q) }
            guard simd_reduce_max(simd_abs(high - low - size)) < 9 else { continue }
            var at = size / 2 - (low + high) / 2, zoom: Float = 1, hits = 0
            for round in 0..<5 {
                var m = simd_float3x3(diagonal: SIMD3(repeating: 1e-3)), r = SIMD3<Float>.zero
                hits = 0
                for x in sight.samples {
                    let u = camera.axes * x.at, v = simd_normalize(camera.axes * x.along)
                    guard let o = map.offset(from: at + u * zoom, along: v, reach: round == 0 ? 5 : round < 3 ? 3 : 2.2) else { continue }
                    let left = SIMD2(-v.y, v.x), row = SIMD3(left.x, left.y, simd_dot(left, u))
                    m += simd_float3x3(row * row.x, row * row.y, row * row.z); r += row * o
                    hits += 1
                }
                let step = m.inverse * r
                if hits > 10 { at += SIMD2(step.x, step.y); zoom += step.z }
            }
            let share = Float(hits) / Float(sight.samples.count)
            guard share > best?.share ?? 0.3 else { continue }
            var isKnown = [Bool](repeating: false, count: map.width * map.height)
            for x in sight.samples {
                let q = at + camera.axes * x.at * zoom, cx = Int(q.x), cy = Int(q.y)
                for yy in cy - 3...cy + 3 { for xx in cx - 3...cx + 3 where xx >= 0 && yy >= 0 && xx < map.width && yy < map.height { isKnown[yy * map.width + xx] = true } }
            }
            let stray = map.points.count { !isKnown[Int($0.at.y) * map.width + Int($0.at.x)] }
            best = (share, Float(stray) / Float(max(1, map.points.count)))
        }
        guard let best else { return nil }
        missing = 1 - best.share; stray = best.stray
    }

    init(missing: Float, stray: Float) { self.missing = missing; self.stray = stray }
}
