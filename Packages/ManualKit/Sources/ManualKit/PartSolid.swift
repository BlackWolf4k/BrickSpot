import Foundation

/// A part as a solid body: a flat profile pushed straight through, plus studs. Read from its single picture in the parts box.
///
/// Part coordinates are millimetres in a right-handed system: x runs away from the viewer to the right, y away to the left, z up.
struct PartSolid: Sendable {
    /// A flat region on a grid of small cells.
    struct Profile: Sendable {
        static let cell: Float = 0.4
        var width: Int, height: Int
        var cells: [Bool]

        @inline(__always) func contains(_ i: Int, _ j: Int) -> Bool { i >= 0 && j >= 0 && i < width && j < height && cells[j * width + i] }
        var size: SIMD2<Float> { SIMD2(Float(width), Float(height)) * Self.cell }
        var fill: Float { Float(cells.lazy.filter { $0 }.count) / Float(max(1, cells.count)) }
        /// How full each quarter of the surrounding rectangle is.
        var quarters: [Float] {
            var full = [Int](repeating: 0, count: 4)
            for j in 0..<height { for i in 0..<width where cells[j * width + i] { full[(2 * j >= height ? 2 : 0) + (2 * i >= width ? 1 : 0)] += 1 } }
            return full.map { min(1, 4 * Float($0) / Float(max(1, cells.count))) }
        }
    }

    struct Stud: Sendable {
        /// Middle of the stud's foot, and the axis it stands along (negative when it points down the axis).
        var foot: SIMD3<Float>, axis: Int, sign: Float
    }

    /// The axis the profile is pushed along, from 0 to `length`; the profile lies in the other two axes, in ascending order.
    let axis: Int
    let length: Float
    let profile: Profile
    var studs: [Stud] = []
    /// Share of the part's picture that this body leaves unexplained.
    var misfit: Float = 1

    var isBox: Bool { profile.fill > 0.995 }
    /// Extent along x, y and z.
    var size: SIMD3<Float> {
        let p = profile.size
        switch axis {
        case 0: return SIMD3(length, p.x, p.y)
        case 1: return SIMD3(p.x, length, p.y)
        default: return SIMD3(p.x, p.y, length)
        }
    }

    /// The profile's two axes.
    static func plane(of axis: Int) -> (Int, Int) { axis == 0 ? (1, 2) : axis == 1 ? (0, 2) : (0, 1) }
}

/// The page directions of the three axes of a part, in pixels per millimetre.
struct Projection: Sendable {
    var axes: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
    /// Points from the part to the viewer.
    let toViewer: SIMD3<Float>
    /// Pseudo-inverse: page position to the nearest point of the plane through the origin that faces the viewer.
    private let back: (SIMD3<Float>, SIMD3<Float>)

    init(_ x: SIMD2<Float>, _ y: SIMD2<Float>, _ z: SIMD2<Float>, up: SIMD3<Float>) {
        axes = (x, y, z)
        let r0 = SIMD3(x.x, y.x, z.x), r1 = SIMD3(x.y, y.y, z.y)
        let d = SIMD3(r0.y * r1.z - r0.z * r1.y, r0.z * r1.x - r0.x * r1.z, r0.x * r1.y - r0.y * r1.x)
        let n = d / (d * d).sum().squareRoot()
        toViewer = (n * up).sum() > 0 ? n : -n
        let a = (r0 * r0).sum(), b = (r0 * r1).sum(), c = (r1 * r1).sum(), det = a * c - b * b
        back = ((r0 * c - r1 * b) / det, (r1 * a - r0 * b) / det)
    }

    /// Of an upright part, turned by quarter turns as `rotation` says, seen by the camera of a drawing.
    init(_ camera: Camera, rotation r: Rotation = .none) {
        // The camera on the other side sees x coming closer and y going away.
        let world = [camera.a, camera.mirrored ? camera.b : -camera.b, camera.c]
        func image(_ i: Int) -> SIMD2<Float> { world[r.target[i]] * r.sign[i] }
        let z = r.target.firstIndex(of: 2)!
        var up = SIMD3<Float>.zero
        up[z] = r.sign[z]
        self.init(image(0), image(1), image(2), up: up)
    }

    @inline(__always) func callAsFunction(_ p: SIMD3<Float>) -> SIMD2<Float> { axes.0 * p.x + axes.1 * p.y + axes.2 * p.z }
    @inline(__always) func lift(_ q: SIMD2<Float>) -> SIMD3<Float> { back.0 * q.x + back.1 * q.y }
}

/// One of the 24 ways to turn a part by quarter turns: part axis i points along world axis `target[i]`.
struct Rotation: Sendable, Hashable {
    var target: [Int]
    var sign: [Float]
    static let none = Rotation(target: [0, 1, 2], sign: [1, 1, 1])

    var isUpright: Bool { target[2] == 2 && sign[2] > 0 }

    static let all: [Rotation] = {
        var out: [Rotation] = []
        for t in [[0, 1, 2], [1, 0, 2], [0, 2, 1], [2, 1, 0], [1, 2, 0], [2, 0, 1]] {
            let isEven = t == [0, 1, 2] || t == [1, 2, 0] || t == [2, 0, 1]
            for s in 0..<8 {
                let sign: [Float] = [s & 1 == 0 ? 1 : -1, s & 2 == 0 ? 1 : -1, s & 4 == 0 ? 1 : -1]
                // Keep turns only; the others would be mirror images.
                if (sign[0] * sign[1] * sign[2] > 0) == isEven { out.append(Rotation(target: t, sign: sign)) }
            }
        }
        return out.sorted { ($0.isUpright ? 0 : 1) < ($1.isUpright ? 0 : 1) }
    }()
}

/// A part as it looks from one side: what is visible at every pixel.
struct PartView: Sendable {
    /// What a pixel shows.
    enum Kind { static let nothing: UInt8 = 0, top: UInt8 = 1, left: UInt8 = 2, right: UInt8 = 3, slanted: UInt8 = 4, cap: UInt8 = 5, stem: UInt8 = 6 }

    var width: Int, height: Int
    var kinds: [UInt8]
    /// Page position of the part's origin inside the picture.
    var origin: SIMD2<Float> = .zero
    /// Triangle of the library shape at each pixel, if it was drawn from one.
    var triangles: [Int32] = []
    /// Where a drawing of the part shows a line; empty if unknown.
    var lines: [Bool] = []

    init(width: Int, height: Int, kinds: [UInt8]) { self.width = width; self.height = height; self.kinds = kinds }

    init(_ solid: PartSolid, _ projection: Projection, mirrored: Bool) {
        let size = solid.size, h = PartSolid.Profile.cell, d = projection.toViewer
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for k in 0..<8 {
            let q = projection(SIMD3(k & 1 == 0 ? 0 : size.x, k & 2 == 0 ? 0 : size.y, k & 4 == 0 ? 0 : size.z))
            low = SIMD2(min(low.x, q.x), min(low.y, q.y)); high = SIMD2(max(high.x, q.x), max(high.y, q.y))
        }
        let margin = 3 + View.studHeight * 2.4 * 1.5
        low -= margin; high += margin
        origin = -low
        width = Int(high.x - low.x) + 1
        height = Int(high.y - low.y) + 1
        kinds = [UInt8](repeating: Kind.nothing, count: width * height)
        var depth = [Float](repeating: -.infinity, count: width * height)
        let (u, v) = PartSolid.plane(of: solid.axis), n = solid.axis
        // Which page plane a face looking along an axis belongs to.
        func kind(_ axis: Int, _ sign: Float) -> UInt8 {
            var normal = SIMD3<Float>.zero
            normal[axis] = sign
            return Self.kind(facing: normal, projection, mirrored: mirrored)
        }
        let front = kind(n, d[n] > 0 ? 1 : -1), along = (kind(u, d[u] > 0 ? 1 : -1), kind(v, d[v] > 0 ? 1 : -1))
        let run = max(abs(d[u]), abs(d[v])), step = run > 0 ? h * 0.5 / run : 1
        let p = solid.profile, su = d[u] > 0 ? 1 : -1, sv = d[v] > 0 ? 1 : -1
        for y in 0..<height { for x in 0..<width {
            let start = projection.lift(SIMD2(Float(x) + 0.5, Float(y) + 0.5) + low)
            // The stretch of the line of sight between the two end faces, from the viewer inwards.
            let t0 = (0 - start[n]) / d[n], t1 = (solid.length - start[n]) / d[n]
            var t = max(t0, t1), end = min(t0, t1), enter = t
            // Skip the empty space around the profile.
            for (axis, extent) in [(u, Float(p.width) * h), (v, Float(p.height) * h)] {
                if abs(d[axis]) < 1e-6 { if start[axis] < 0 || start[axis] > extent { enter = -.infinity }; continue }
                let a = -start[axis] / d[axis], b = (extent - start[axis]) / d[axis]
                enter = min(enter, max(a, b)); end = max(end, min(a, b))
            }
            guard enter >= end else { continue }
            var isFirst = enter + step >= t, last = (-1, -1)
            if !isFirst { t = enter + step }
            while t >= end {
                let q = start + d * t
                let i = Int((q[u] / h).rounded(.down)), j = Int((q[v] / h).rounded(.down))
                if (i, j) != last || isFirst {
                    if p.contains(i, j) {
                        let k = y * width + x
                        depth[k] = t
                        kinds[k] = isFirst ? front : Self.wall(p, i, j, su, sv, along)
                        break
                    }
                    last = (i, j)
                }
                isFirst = false
                t -= step
            }
        } }
        // Studs that face the viewer, the farthest first.
        for s in solid.studs.sorted(by: { ($0.foot * d).sum() < ($1.foot * d).sum() }) where d[s.axis] * s.sign > 0 {
            let (su, sv) = PartSolid.plane(of: s.axis)
            var e1 = SIMD3<Float>.zero, e2 = e1, up = e1
            e1[su] = 1; e2[sv] = 1; up[s.axis] = s.sign
            let p1 = projection(e1), p2 = projection(e2), rise = projection(up), det = p1.x * p2.y - p1.y * p2.x
            let foot = projection(s.foot) - low, r = View.studRadius
            let reach = SIMD2((p1.x * p1.x + p2.x * p2.x).squareRoot(), (p1.y * p1.y + p2.y * p2.y).squareRoot()) * r + SIMD2(abs(rise.x), abs(rise.y)) * View.studHeight + 1
            for y in max(0, Int(foot.y - reach.y))...min(height - 1, max(0, Int(foot.y + reach.y))) { for x in max(0, Int(foot.x - reach.x))...min(width - 1, max(0, Int(foot.x + reach.x))) {
                let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - foot
                func isInside(_ t: Float) -> Bool {
                    let w = q - rise * t, a = (w.x * p2.y - w.y * p2.x) / det, b = (p1.x * w.y - p1.y * w.x) / det
                    return a * a + b * b <= r * r
                }
                let isCap = isInside(View.studHeight)
                guard isCap || stride(from: Float(0), to: View.studHeight, by: 0.3).contains(where: isInside) else { continue }
                let k = y * width + x, near = ((s.foot + up * View.studHeight) * d).sum()
                // Something of the body may stand in front of the stud.
                if kinds[k] != Kind.nothing, depth[k] > near + 3.5 { continue }
                kinds[k] = isCap ? Kind.cap : Kind.stem
            } }
        }
    }

    /// The side of an upright brick that looks in the given direction of the part.
    static func kind(facing normal: SIMD3<Float>, _ p: Projection, mirrored: Bool) -> UInt8 {
        let q = p(normal)
        // Up is straight up on the page; of the others, one side leans left and one leans right.
        return abs(q.x) < 0.01 ? Kind.top : q.x < 0 ? Kind.left : Kind.right
    }

    /// Side of a wall cell; walls that are neither level nor upright are slanted.
    private static func wall(_ p: PartSolid.Profile, _ i: Int, _ j: Int, _ su: Int, _ sv: Int, _ along: (UInt8, UInt8)) -> UInt8 {
        @inline(__always) func isStraight(_ inside: (Int) -> (Int, Int), _ outside: (Int) -> (Int, Int)) -> Bool {
            // Seven cells in a row, the thickness of a plate at most, wherever this one is among them.
            var run = 1
            for step in [1, -1] {
                var k = step
                while run < 7 {
                    let a = inside(k), b = outside(k)
                    if !p.contains(a.0, a.1) || p.contains(b.0, b.1) { break }
                    run += 1; k += step
                }
            }
            return run == 7
        }
        // The cell before this one lies one step towards the viewer.
        let u = !p.contains(i + su, j), v = !p.contains(i, j + sv)
        let isU = u && isStraight({ (i, j + $0) }, { (i + su, j + $0) }), isV = v && isStraight({ (i + $0, j) }, { (i + $0, j + sv) })
        if isU, !isV { return along.0 }
        if isV, !isU { return along.1 }
        return Kind.slanted
    }
}
