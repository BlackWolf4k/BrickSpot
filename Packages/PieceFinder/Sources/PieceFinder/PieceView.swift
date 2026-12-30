import BrickParts
import Foundation
import simd

/// How a piece lies: turned, and its middle at a place above the table in millimetres.
struct Placement: Sendable {
    var turn: simd_quatf
    var at: SIMD3<Float>
}

/// Looks straight down on the table. Pixels are counted from the point below the camera, x to the right and y down.
struct Overhead: Sendable, Equatable {
    /// Distance of the picture plane in pixels, and of the table in millimetres.
    var focal: Float, distance: Float

    var scale: Float { focal / distance }

    func callAsFunction(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(p.x, -p.y) * (focal / (distance - p.z)) }

    /// The place at the given height that shows up at a pixel.
    func place(_ q: SIMD2<Float>, height: Float = 0) -> SIMD3<Float> { let k = (distance - height) / focal; return SIMD3(q.x * k, -q.y * k, height) }

    func scaled(_ k: Float) -> Overhead { Overhead(focal: focal * k, distance: distance) }
}

/// A piece as the camera sees it: what it covers, and the lines on it.
struct PieceView: Sendable {
    /// A point on a line. `normal` is square to the line and, on the outline, points away from the piece.
    struct Point: Sendable {
        var at: SIMD2<Float>, normal: SIMD2<Float>, strength: Float
        /// Height above the table in millimetres.
        var height: Float = 0
        /// How many pixels of line it stands for.
        var length: Float = 1
        var kind = Shape.Line.other
    }

    /// Bricks are made a little smaller than their grid, so that they fit next to each other, and their edges are rounded. That much farther in
    /// than on the drawing is where the outline shows in a photo, in millimetres.
    static let play: Float = 0.24
    /// Clear plastic bends the light, so what lies below seems to be nearer to its surface, by this share of the way.
    private static let lift: Float = 0.355

    let width: Int, height: Int
    /// Photo position of this view's first pixel, counted from below the camera.
    let corner: SIMD2<Float>
    /// Number of the triangle at each pixel, -1 for none.
    let triangles: [Int32]
    private let isPrinted: Bool, isRounded: [Bool]
    /// 1 on the outline, 2 on other lines, 3 on those that shine through clear plastic, otherwise 0.
    private(set) var marks: [UInt8]
    private(set) var outline: [Point] = []
    private(set) var inner: [Point] = []
    /// Lines further down that shine through clear plastic.
    private(set) var through: [Point] = []

    /// How much a line in the photo at some pixel of the piece speaks against it, if the piece has none there. On a rounded surface it is mostly the
    /// reflection of a lamp, and what is printed on a piece is not known.
    @inline(__always) func weight(ofStray k: Int) -> Float { isPrinted ? 0 : isRounded[Int(triangles[k])] ? 0.3 : 1 }

    /// If the piece lies on its side `pose` as it should, only what can be seen of it then has to be drawn.
    init?(_ shape: Shape, _ placement: Placement, _ camera: Overhead, margin: Int = 3, pose: Int? = nil) {
        let m = simd_float3x3(placement.turn), at = placement.at, f = camera.focal, d = camera.distance
        // x and y in pixels, z is how near it is in millimetres; close enough to straight for a small piece.
        func project(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = m * p + at, k = f / (d - q.z); return SIMD3(q.x * k, -q.y * k, q.z) }
        let front = pose.map(shape.front)
        var points = (front?.corners ?? shape.corners).map(project), low = SIMD2<Float>(repeating: .infinity), high = -low
        for p in points { low = simd_min(low, SIMD2(p.x, p.y)); high = simd_max(high, SIMD2(p.x, p.y)) }
        low = low.rounded(.down) - Float(margin); high = high.rounded(.up) + Float(margin)
        let w = Int(high.x - low.x), h = Int(high.y - low.y)
        guard w > 2 * margin, h > 2 * margin, w < 2400, h < 2400 else { return nil }
        width = w; height = h; corner = low
        isPrinted = shape.isPrinted; isRounded = shape.isRounded
        for i in points.indices { points[i].x -= low.x; points[i].y -= low.y }
        var raster = Raster(width: w, height: h)
        raster.draw(points, numbers: front?.triangles)
        triangles = raster.triangle
        let near = raster.nearness, eye = SIMD3<Float>(0, 0, d) - at
        marks = [UInt8](repeating: 0, count: w * h)
        // The outline runs along the rim of what is covered, one point per pixel.
        for y in 2..<(h - 2) { for x in 2..<(w - 2) {
            let i = y * w + x
            guard triangles[i] >= 0, triangles[i - 1] < 0 || triangles[i + 1] < 0 || triangles[i - w] < 0 || triangles[i + w] < 0 else { continue }
            marks[i] = 1
            var g = SIMD2<Float>.zero
            for b in -2...2 { for a in -2...2 where triangles[i + b * w + a] < 0 { g += SIMD2(Float(a), Float(b)) } }
            let size = simd_length(g)
            guard size > 0 else { continue }
            let n = g / size
            // Slanted lines have fewer pixels for their length.
            outline.append(Point(at: SIMD2(Float(x) + 0.5, Float(y) + 0.5) + n * (0.5 - Self.play * f / (d - near[i])) + low, normal: n, strength: 1, height: near[i], length: 1 / max(abs(n.x), abs(n.y))))
        } }
        // Turned towards the camera, because the walls are drawn from both sides.
        func normal(_ t: Int32) -> SIMD3<Float> { let n = m * shape.normals[Int(t)]; return simd_dot(n, eye) < 0 ? -n : n }
        /// How clearly the two sides of a line at `p` differ.
        func contrast(_ p: SIMD2<Float>, _ n: SIMD2<Float>) -> Float {
            let a = p + n * 1.6, b = p - n * 1.6
            func index(_ q: SIMD2<Float>) -> Int? { let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)); return x >= 0 && y >= 0 && x < w && y < h ? y * w + x : nil }
            guard let i = index(a), let j = index(b), triangles[i] >= 0, triangles[j] >= 0 else { return 0 }
            let bend = 1 - simd_dot(normal(triangles[i]), normal(triangles[j])), jump = abs(near[i] - near[j])
            return min(1, max(bend * 1.6, jump > 0.5 ? 0.6 : 0))
        }
        /// Direction of the line at each pixel, to leave out a second one right beside it.
        var directions = [SIMD2<Float>](repeating: .zero, count: w * h)
        func isFree(_ i: Int, _ n: SIMD2<Float>) -> Bool {
            guard marks[i] == 0 else { return false }
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] {
                let j = i + dy * w + dx, away = SIMD2(Float(dx), Float(dy))
                if marks[j] == 1 { return false }
                if marks[j] > 1, abs(simd_dot(directions[j], n)) > 0.9, abs(simd_dot(away, n)) > 0.8 * simd_length(away) { return false }
            }
            return true
        }
        func add(_ p: SIMD2<Float>, _ n: SIMD2<Float>, _ kind: Shape.Line = .other) {
            let i = Int(p.y) * w + Int(p.x)
            guard isFree(i, n) else { return }
            let strength = contrast(p, n)
            guard strength > 0.12 else { return }
            marks[i] = 2; directions[i] = n
            inner.append(Point(at: p + low, normal: n, strength: strength, height: near[i].isFinite ? near[i] : at.z, length: 1 / max(abs(n.x), abs(n.y)), kind: kind))
        }
        // The sharp edges, as far as nothing is in front of them, or only clear plastic.
        var hidden: [Point] = []
        for k in front?.edges ?? Array(0..<(shape.edges.count / 2)) {
            var a = project(shape.edges[2 * k]), b = project(shape.edges[2 * k + 1])
            a.x -= low.x; a.y -= low.y; b.x -= low.x; b.y -= low.y
            let e = SIMD2(b.x - a.x, b.y - a.y), length = simd_length(e)
            guard length > 0.05 else { continue }
            let n = SIMD2(-e.y, e.x) / length, count = max(1, Int(length * 1.4))
            for i in 0...count {
                let p = a + (b - a) * ((Float(i) + 0.5) / Float(count + 1)), x = Int(p.x), y = Int(p.y)
                guard x > 0, y > 0, x < w - 1, y < h - 1, marks[y * w + x] == 0 else { continue }
                var farthest = Float.infinity
                for yy in y - 1...y + 1 { for xx in x - 1...x + 1 { farthest = min(farthest, near[yy * w + xx]) } }
                if p.z > farthest - 0.3 { add(SIMD2(p.x, p.y), n, shape.kinds[k]) } else if shape.isClear, triangles[y * w + x] >= 0 {
                    let height = p.z + Self.lift * (near[y * w + x] - p.z), q = (SIMD2(p.x, p.y) + low) * ((d - p.z) / (d - height)) - low
                    if q.x > 1, q.y > 1, q.x < Float(w - 1), q.y < Float(h - 1) { hidden.append(Point(at: q, normal: n, strength: 1, height: p.z, length: 1 / max(abs(n.x), abs(n.y)), kind: shape.kinds[k])) }
                }
            }
        }
        // Round sides have no edges of their own; they end where something farther away appears.
        for y in 2..<(h - 2) { for x in 2..<(w - 2) {
            let i = y * w + x
            guard triangles[i] >= 0, marks[i] == 0 else { continue }
            let here = near[i]
            guard near[i - 1] < here - 0.6 || near[i + 1] < here - 0.6 || near[i - w] < here - 0.6 || near[i + w] < here - 0.6 else { continue }
            var hasLine = false
            for b in -1...1 { for a in -1...1 where marks[i + b * w + a] != 0 { hasLine = true } }
            guard !hasLine else { continue }
            var g = SIMD2<Float>.zero
            for b in -2...2 { for a in -2...2 where near[i + b * w + a] < here - 0.6 { g += SIMD2(Float(a), Float(b)) } }
            let size = simd_length(g)
            if size > 0 { add(SIMD2(Float(x) + 0.5, Float(y) + 0.5), g / size) }
        } }
        guard outline.count > 8 else { return nil }
        // Whatever is in front comes first.
        for p in hidden {
            let i = Int(p.at.y) * w + Int(p.at.x)
            guard triangles[i] >= 0, isFree(i, p.normal) else { continue }
            marks[i] = 3; directions[i] = p.normal
            through.append(Point(at: p.at + low, normal: p.normal, strength: 1, height: p.height, length: p.length, kind: p.kind))
        }
    }
}
