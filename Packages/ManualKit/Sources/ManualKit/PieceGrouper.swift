import Foundation

/// Which side of an upright brick a flat face belongs to.
enum Plane: UInt8, Sendable, Codable, CaseIterable { case top, left, right }

/// The true shape of one face, unprojected from the drawing.
struct FaceShape: Sendable {
    var plane: Plane
    /// Extent in millimetres along the plane's two directions: (a, b) for the top, (b, c) and (a, c) for the sides.
    var size: SIMD2<Float>
    /// How much of its bounding rectangle the (convex) outline fills; 1 for rectangles, 0.79 for circles.
    var fill: Float
    /// Share of the outline's area that is really this face; studs and other pieces hide the rest.
    var solidity: Float
    var isStud: Bool
}

/// The camera of a drawing: page directions of the model's three axes, in pixels per millimetre.
struct Camera: Sendable {
    var scale: Float
    /// Seen from the other side: left and right are swapped compared with the parts boxes.
    var mirrored: Bool
    /// Pixels that printed lines take away from the width of a face.
    var line: Float = 2.2

    /// Directions along the long shallow axis, the short steep axis, and up.
    var a: SIMD2<Float> { (mirrored ? SIMD2(View.a.x, -View.a.y) : View.a) * scale }
    var b: SIMD2<Float> { (mirrored ? SIMD2(View.b.x, -View.b.y) : View.b) * scale }
    var c: SIMD2<Float> { View.c * scale }

    /// Brightness of a side compared with the top of the same piece; the light never moves.
    func shade(_ plane: Plane) -> Float {
        switch plane {
        case .top: 1
        case .left: mirrored ? 0.956 : 0.925
        case .right: mirrored ? 1.018 : 1.035
        }
    }

    /// Whether two faces have the brightness their directions would give them on one straight-sided piece.
    func agrees(_ p: RGB, _ plane: Plane, _ q: RGB, _ other: Plane) -> Bool {
        let expected = Float(q.luma) * shade(plane) / shade(other)
        return abs(Float(p.luma) - expected) <= max(3.2, expected * 0.024)
    }

    /// Direction in which a plane faces; studs stick out this way.
    func normal(_ plane: Plane) -> SIMD2<Float> {
        switch plane {
        case .top: c
        case .left: mirrored ? -b : -a
        case .right: mirrored ? a : b
        }
    }

    func axes(_ plane: Plane) -> (SIMD2<Float>, SIMD2<Float>) {
        switch plane {
        case .top: (a, b)
        case .left: mirrored ? (a, c) : (b, c)
        case .right: mirrored ? (b, c) : (a, c)
        }
    }
}

/// The convex outline of a set of pixels.
struct Outline: Sendable {
    var points: [SIMD2<Float>] = []
    var area: Float = 0

    init() {}

    init(rows: ArraySlice<(Int32, Int32)>, top: Int) {
        var upper: [SIMD2<Float>] = [], lower: [SIMD2<Float>] = []
        func turn(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        // Left and right chains from top to bottom.
        for (k, r) in rows.enumerated() where r.1 >= r.0 {
            for y in [Float(top + k), Float(top + k + 1)] {
                let l = SIMD2(Float(r.0), y), q = SIMD2(Float(r.1 + 1), y)
                while upper.count >= 2, turn(upper[upper.count - 2], upper[upper.count - 1], l) >= 0 { upper.removeLast() }
                upper.append(l)
                while lower.count >= 2, turn(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
                lower.append(q)
            }
        }
        points = upper + lower.reversed()
        for i in points.indices { let p = points[i], q = points[(i + 1) % points.count]; area += p.x * q.y - p.y * q.x }
        area = abs(area) / 2
    }

    /// Smallest box around the outline whose sides run along the two given directions (allowing for slight perspective).
    func box(_ e1: SIMD2<Float>, _ e2: SIMD2<Float>, line: Float) -> (size: SIMD2<Float>, fill: Float) {
        func adjusted(_ e: SIMD2<Float>) -> SIMD2<Float> {
            let length = (e * e).sum().squareRoot(), u = e / length
            var sum = SIMD2<Float>.zero, total: Float = 0
            for i in points.indices {
                var d = points[(i + 1) % points.count] - points[i]
                let n = (d * d).sum().squareRoot()
                guard n > 5 else { continue }
                if (d * u).sum() < 0 { d = -d }
                if abs(d.x * u.y - d.y * u.x) < 0.075 * n { sum += d; total += n }
            }
            guard total > 12 else { return e }
            return sum / (sum * sum).sum().squareRoot() * length
        }
        let p = adjusted(e1), q = adjusted(e2), det = p.x * q.y - p.y * q.x
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for v in points {
            let w = SIMD2((v.x * q.y - v.y * q.x) / det, (p.x * v.y - p.y * v.x) / det)
            low = SIMD2(min(low.x, w.x), min(low.y, w.y)); high = SIMD2(max(high.x, w.x), max(high.y, w.y))
        }
        let size = high - low
        let hidden = SIMD2(line / (p * p).sum().squareRoot(), line / (q * q).sum().squareRoot())
        return (size + hidden, area / max(1, size.x * size.y * abs(det)))
    }
}

/// The faces of a drawing, grouped into pieces.
struct PieceGroups: Sendable {
    /// One flat side of a piece; a studded top is a single surface although the studs cut it into many faces.
    struct Surface: Sendable {
        var area = 0
        var color = RGB(0, 0, 0)
        var outline = Outline()
        var shape: FaceShape?
        var studs = 0
        var group = 0
    }

    /// Group of each face (0-based face index), numbered from 0.
    var groupOfFace: [Int]
    /// Surface of each face; stud tops and stud sides have none.
    var surfaceOfFace: [Int?]
    var surfaces: [Surface]
    /// For the round top of a stud, the plane it lies in.
    var isStud: [Plane?]
    var count: Int
    var camera: Camera
}

enum PieceGrouper {
    private struct Sets {
        var parent: [Int]
        init(_ n: Int) { parent = Array(0..<n) }
        mutating func root(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        mutating func join(_ i: Int, _ j: Int) { let a = root(i), b = root(j); if a != b { parent[a] = b } }
    }

    static func group(faces: FaceMap, map: InkMap, graph: FaceGraph, scale: Float, mirrored: Bool? = nil, line: Float = 2.2) -> PieceGroups {
        let n = faces.faces.count
        let single = Self.outlines(faces, owner: Array(0..<n), count: n)
        let camera = mirrored.map { Camera(scale: scale, mirrored: $0, line: line) } ?? [false, true].map { Camera(scale: scale, mirrored: $0, line: line) }.max { rectangularity(faces, single, $0) < rectangularity(faces, single, $1) }!
        let dark = faces.faces.map { $0.color.luma < InkMap.inkLuma }
        var shapes = [FaceShape?](repeating: nil, count: n)
        for i in 0..<n where faces.faces[i].area >= 12 && !dark[i] { shapes[i] = shape(area: faces.faces[i].area, single[i], camera) }

        var touching = [[(face: Int, length: Float)]](repeating: [], count: n)
        for e in graph.edges where e.a > 0 && e.b > 0 && e.plain > e.red {
            touching[Int(e.a) - 1].append((Int(e.b) - 1, e.plain))
            touching[Int(e.b) - 1].append((Int(e.a) - 1, e.plain))
        }

        // All visible surface around the foot of a stud belongs to the piece the stud stands on.
        var pieces = Sets(n), sides = Sets(n)
        var studsOn = [Int](repeating: 0, count: n)
        for i in 0..<n { if let cap = shapes[i], cap.isStud {
            let f = faces.faces[i].bounds, shade = faces.faces[i].color
            let (e1, e2) = camera.axes(cap.plane)
            let foot = SIMD2(Float(f.x) + Float(f.width) / 2, Float(f.y) + Float(f.height) / 2) - camera.normal(cap.plane) * View.studHeight
            var hits: [Int: Int] = [:]
            for radius in [Float(1.22), 1.36] { for k in 0..<20 {
                let t = Float(k) / 20 * 2 * .pi
                let p = foot + (e1 * cos(t) + e2 * sin(t)) * View.studRadius * radius
                let x = Int(p.x), y = Int(p.y)
                guard x >= 0, y >= 0, x < faces.width, y < faces.height else { continue }
                let g = Int(faces.labels[y * faces.width + x]) - 1
                guard g >= 0, g != i, !dark[g], shapes[g]?.isStud != true, samePlastic(faces.faces[g].color, shade), abs(faces.faces[g].color.luma - shade.luma) <= max(4, shade.luma / 17) else { continue }
                hits[g, default: 0] += 1
            } }
            let ground = hits.filter { $0.value >= 2 || faces.faces[$0.key].area < 40 }.keys.sorted()
            for g in ground { pieces.join(g, i); sides.join(g, ground[0]) }
            if let g = ground.first { studsOn[g] += 1 }
        } }
        for i in 0..<n where dark[i] {
            if let cap = touching[i].filter({ shapes[$0.face]?.isStud == true }).max(by: { $0.length < $1.length }) { pieces.join(i, cap.face) }
        }

        for (i, j) in cutByArrows(faces, map, dark) where shapes[i]?.isStud != true && shapes[j]?.isStud != true { pieces.join(i, j); sides.join(i, j) }

        // From here on work with whole surfaces instead of the fragments between studs.
        var surfaceOfFace = [Int?](repeating: nil, count: n), number: [Int: Int] = [:], surfaces: [PieceGroups.Surface] = []
        for i in 0..<n where !dark[i] && shapes[i]?.isStud != true {
            let r = sides.root(i)
            if number[r] == nil { number[r] = surfaces.count; surfaces.append(.init()) }
            let k = number[r]!
            surfaceOfFace[i] = k
            if faces.faces[i].area > surfaces[k].area { surfaces[k].color = faces.faces[i].color }
            surfaces[k].area += faces.faces[i].area
            surfaces[k].studs += studsOn[i]
        }
        let joined = Self.outlines(faces, owner: surfaceOfFace.map { $0 ?? -1 }, count: surfaces.count)
        for k in surfaces.indices {
            surfaces[k].outline = joined[k]
            guard surfaces[k].area >= 12 else { continue }
            surfaces[k].shape = shape(area: surfaces[k].area, joined[k], camera)
        }
        var borders: [SIMD2<Int32>: FaceGraph.Edge] = [:]
        for e in graph.edges where e.a > 0 && e.b > 0 {
            guard let p = surfaceOfFace[Int(e.a) - 1], let q = surfaceOfFace[Int(e.b) - 1], p != q else { continue }
            let flip = p > q
            var t = borders[SIMD2(Int32(min(p, q)), Int32(max(p, q)))] ?? FaceGraph.Edge(a: Int32(min(p, q)), b: Int32(max(p, q)))
            t.red += e.red; t.plain += e.plain
            t.aAbove += flip ? e.bAbove : e.aAbove; t.bAbove += flip ? e.aAbove : e.bAbove
            t.aLeft += flip ? e.bLeft : e.aLeft; t.bLeft += flip ? e.aLeft : e.bLeft
            borders[SIMD2(t.a, t.b)] = t
        }

        // Two sides of one brick meet at an edge that points towards the viewer.
        var firstFace = [Int](repeating: -1, count: surfaces.count)
        for i in 0..<n { if let k = surfaceOfFace[i] { if firstFace[k] < 0 { firstFace[k] = i } else { pieces.join(i, firstFace[k]) } } }
        for e in borders.values where e.red < 0.5 * (e.red + e.plain) {
            let i = Int(e.a), j = Int(e.b)
            guard let p = surfaces[i].shape, let q = surfaces[j].shape, p.plane != q.plane, samePlastic(surfaces[i].color, surfaces[j].color) else { continue }
            // Slanted faces do not have the shade of a straight side; those must line up edge to edge instead.
            let straight = camera.agrees(surfaces[i].color, p.plane, surfaces[j].color, q.plane)
            let widths = (joined[i].width, joined[j].width), heights = (joined[i].height, joined[j].height)
            let wide = straight ? 0.45 * min(widths.0, widths.1) : 0.8 * max(widths.0, widths.1)
            let tall = straight ? 0.45 * min(heights.0, heights.1) : 0.8 * max(heights.0, heights.1)
            let meets: Bool = switch (p.plane, q.plane) {
            case (.top, _): e.aAbove > 4 * e.bAbove && e.aAbove > wide
            case (_, .top): e.bAbove > 4 * e.aAbove && e.bAbove > wide
            case (.left, .right): e.aLeft > 4 * e.bLeft && e.aLeft > tall
            case (.right, .left): e.bLeft > 4 * e.aLeft && e.bLeft > tall
            default: false
            }
            if meets { pieces.join(firstFace[i], firstFace[j]) }
        }

        // Rings, holes and slivers go to the piece that surrounds them.
        let small = Int(30 * scale * scale)
        for _ in 0..<3 {
            var moved = false
            for i in 0..<n where faces.faces[i].area < small || dark[i] {
                let mine = pieces.root(i)
                var around: [Int: Float] = [:], all: Float = 0
                for t in touching[i] { all += t.length; let r = pieces.root(t.face); if r != mine, dark[i] || dark[t.face] || samePlastic(faces.faces[t.face].color, faces.faces[i].color) { around[r, default: 0] += t.length } }
                // A face that already belongs to something bigger stays there.
                guard let best = around.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), best.value > 0.5 * all, touching[i].allSatisfy({ pieces.root($0.face) != mine }) else { continue }
                pieces.join(i, best.key)
                moved = true
            }
            if !moved { break }
        }

        var order: [Int: Int] = [:]
        let groups = (0..<n).map { i -> Int in let r = pieces.root(i); if let k = order[r] { return k }; order[r] = order.count; return order.count - 1 }
        for i in 0..<n { if let k = surfaceOfFace[i] { surfaces[k].group = groups[i] } }
        return PieceGroups(groupOfFace: groups, surfaceOfFace: surfaceOfFace, surfaces: surfaces, isStud: shapes.map { $0.flatMap { $0.isStud ? $0.plane : nil } }, count: order.count, camera: camera)
    }

    /// Pairs of faces that are really one, but have a green arrow printed across them.
    private static func cutByArrows(_ faces: FaceMap, _ map: InkMap, _ dark: [Bool]) -> [(Int, Int)] {
        let w = faces.width, h = faces.height
        var votes: [SIMD2<Int32>: Int] = [:]
        func scan(_ count: Int, _ index: (Int) -> Int) {
            var last = -1, lastAt = 0, arrow = 0
            for k in 0..<count {
                let i = index(k)
                if map.overlay[i] { if !map.stroke[i] { arrow += 1 }; continue }
                let f = Int(faces.labels[i]) - 1
                if f < 0 || dark[f] { if faces.labels[i] == FaceMap.background { last = -1; arrow = 0 }; continue }
                if last >= 0, f != last, arrow >= 2, k - lastAt < 26, arrow * 3 >= k - lastAt - 1, faces.faces[f].color.distance(to: faces.faces[last].color) <= 9 {
                    votes[SIMD2(Int32(min(f, last)), Int32(max(f, last))), default: 0] += 1
                }
                last = f; lastAt = k; arrow = 0
            }
        }
        guard map.overlay.contains(true) else { return [] }
        for y in 0..<h { scan(w) { y * w + $0 } }
        for x in 0..<w { scan(h) { $0 * w + x } }
        return votes.filter { $0.value >= 3 }.keys.map { (Int($0.x), Int($0.y)) }.sorted { $0 < $1 }
    }

    /// Same plastic in a different light: channels keep their proportions.
    static func samePlastic(_ p: RGB, _ q: RGB) -> Bool {
        let s = max(1, Float(p.luma)) / max(1, Float(q.luma))
        guard s > 0.72, s < 1.39 else { return abs(p.luma - q.luma) < 14 && p.distance(to: q) < 45 }
        let d = abs(Float(p.r) - Float(q.r) * s) + abs(Float(p.g) - Float(q.g) * s) + abs(Float(p.b) - Float(q.b) * s)
        return d < 14 + 0.16 * Float(max(p.luma, q.luma))
    }

    static func shape(area: Int, _ outline: Outline, _ camera: Camera) -> FaceShape? {
        var best: FaceShape?, score: Float = 0
        for plane in Plane.allCases {
            let (e1, e2) = camera.axes(plane)
            let (size, fill) = outline.box(e1, e2, line: camera.line)
            // A stud top is a circle of known size, which makes an ellipse of known width and height in the drawing.
            let wide = 2 * View.studRadius * (e1.x * e1.x + e2.x * e2.x).squareRoot() - camera.line * 0.9, tall = 2 * View.studRadius * (e1.y * e1.y + e2.y * e2.y).squareRoot() - camera.line * 0.7
            let slack = 1.3 + 0.9 * camera.scale
            let round = abs(size.x - size.y) < 1.3 && min(size.x, size.y) > 3.7 && max(size.x, size.y) < 6.1 && fill > 0.57 && fill < 0.88
                && abs(outline.width - wide) < slack && abs(outline.height - tall) < slack
            let s = round ? 0.95 : fill
            if s > score { score = s; best = FaceShape(plane: plane, size: size, fill: fill, solidity: Float(area) / max(1, outline.area), isStud: round && Float(area) > 0.62 * outline.area) }
        }
        return best
    }

    private static func rectangularity(_ faces: FaceMap, _ outlines: [Outline], _ camera: Camera) -> Float {
        var total: Float = 0
        for i in faces.faces.indices where faces.faces[i].area >= 60 && faces.faces[i].color.luma >= InkMap.inkLuma {
            total += min(900, Float(faces.faces[i].area)) * Plane.allCases.map { let (p, q) = camera.axes($0); return outlines[i].box(p, q, line: camera.line).fill }.max()!
        }
        return total
    }

    /// Outlines of sets of faces; `owner` maps each face to its set, or -1.
    static func outlines(_ faces: FaceMap, owner: [Int], count: Int) -> [Outline] {
        var top = [Int](repeating: .max, count: count), bottom = [Int](repeating: 0, count: count)
        for (i, f) in faces.faces.enumerated() where owner[i] >= 0 { top[owner[i]] = min(top[owner[i]], f.bounds.y); bottom[owner[i]] = max(bottom[owner[i]], f.bounds.maxY) }
        var start = [Int](repeating: 0, count: count + 1)
        for k in 0..<count { start[k + 1] = start[k] + max(0, bottom[k] - min(top[k], bottom[k])) }
        var rows = [(Int32, Int32)](repeating: (Int32.max, -1), count: start[count])
        for y in 0..<faces.height { for x in 0..<faces.width {
            let f = Int(faces.labels[y * faces.width + x])
            guard f > 0, owner[f - 1] >= 0 else { continue }
            let k = start[owner[f - 1]] + y - top[owner[f - 1]]
            rows[k] = (min(rows[k].0, Int32(x)), max(rows[k].1, Int32(x)))
        } }
        return (0..<count).map { Outline(rows: rows[start[$0]..<start[$0 + 1]], top: top[$0]) }
    }
}

extension Outline {
    var width: Float { (points.map(\.x).max() ?? 0) - (points.map(\.x).min() ?? 0) }
    var height: Float { (points.map(\.y).max() ?? 0) - (points.map(\.y).min() ?? 0) }
}
