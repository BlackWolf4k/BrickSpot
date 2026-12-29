import BrickParts
import Foundation
import Synchronization
import simd

/// The exact form of a part, and the ways it can lie on a table.
public struct Shape: Sendable {
    /// One way to come to rest: the part turned so that the table is at z = 0, with its middle above the origin.
    public struct Pose: Sendable {
        let turn: simd_quatf
        /// Share of throws that end up like this.
        public fileprivate(set) var chance: Float
        /// How high its middle and its highest point are above the table.
        let height: Float, top: Float
        /// Length and width of what it covers, in millimetres.
        let size: SIMD2<Float>
        /// Share of its outline that runs neither along nor across.
        var askew: Float = 0
    }

    public let title: String
    /// Made of clear plastic, so that the edges further down shine through.
    public let isClear: Bool
    /// Different for every shape, as long as the program runs.
    let id: Int32
    private static let count = Mutex<Int32>(0)
    let corners: [SIMD3<Float>]
    let colors: [Int32]
    /// Sharp edges, two points each.
    let edges: [SIMD3<Float>]
    /// Rims of studs and of the dents below them, which tell plates and tiles apart, are counted on their own.
    enum Line: UInt8, Sendable { case other, stud, dent }
    let kinds: [Line]
    /// Middle of the dent under each stud, and the direction it opens to.
    let dents: [(at: SIMD3<Float>, up: SIMD3<Float>)]
    /// Direction each triangle faces.
    let normals: [SIMD3<Float>]
    public private(set) var poses: [Pose]
    /// Largest distance from the middle.
    let radius: Float
    /// How much it covers at most, in square millimetres.
    var spread: Float { poses.map { $0.size.x * $0.size.y }.max() ?? 0 }

    public init?(title: String, mesh: Mesh, isClear: Bool = false) {
        guard mesh.corners.count >= 12 else { return nil }
        let plain = mesh.edges.count / 2, mesh = mesh.withDents()
        self.title = title
        self.isClear = isClear
        id = Self.count.withLock { $0 += 1; return $0 }
        // Parts are thin-walled, so the middle of the surface is close to the centre of gravity.
        var sum = SIMD3<Float>.zero, total: Float = 0
        for k in stride(from: 0, to: mesh.corners.count, by: 3) {
            let (a, b, c) = (mesh.corners[k], mesh.corners[k + 1], mesh.corners[k + 2]), area = simd_length(simd_cross(b - a, c - a))
            sum += (a + b + c) / 3 * area; total += area
        }
        guard total > 0 else { return nil }
        let middle = sum / total
        corners = mesh.corners.map { $0 - middle }
        colors = mesh.colors
        edges = mesh.edges.map { $0 - middle }
        dents = mesh.dents.map { ($0.at - middle, $0.up) }
        kinds = (0..<(mesh.edges.count / 2)).map { k in
            if k >= plain { return .dent }
            let a = mesh.edges[2 * k], b = mesh.edges[2 * k + 1]
            func isOn(_ s: (foot: SIMD3<Float>, up: SIMD3<Float>)) -> Bool {
                [a, b].allSatisfy { p in let d = p - s.foot, h = simd_dot(d, s.up); return h > -0.1 && h < 2.2 && simd_length_squared(d - h * s.up) < 6.5 }
            }
            return mesh.studs.contains(where: isOn) ? .stud : .other
        }
        normals = (0..<mesh.triangleCount).map { t in
            let n = simd_cross(mesh.corners[3 * t + 1] - mesh.corners[3 * t], mesh.corners[3 * t + 2] - mesh.corners[3 * t]), size = simd_length(n)
            return size > 0 ? n / size : SIMD3(0, 0, 1)
        }
        radius = corners.map { simd_length($0) }.max()!
        poses = []
        for p in Self.restingPoses(corners) {
            if let k = poses.firstIndex(where: { isSame($0, p) }) { poses[k].chance += p.chance } else { poses.append(p) }
        }
        poses.sort { $0.chance > $1.chance }
        for k in poses.indices {
            guard let v = PieceView(self, Placement(turn: poses[k].turn, at: SIMD3(0, 0, poses[k].height)), Overhead(focal: 660, distance: 300)) else { continue }
            poses[k].askew = Float(v.outline.filter { min(abs($0.normal.x), abs($0.normal.y)) > 0.2 }.count) / Float(max(1, v.outline.count))
        }
    }

    /// Whether the part looks just the same on two of its sides, from wherever one looks at it, when it is turned by a quarter or by half.
    private func isSame(_ a: Pose, _ b: Pose) -> Bool {
        guard simd_reduce_max(simd_abs(a.size - b.size)) < 0.1, abs(a.top - b.top) < 0.1, abs(a.height - b.height) < 0.4 else { return false }
        func view(_ p: Pose, _ quarters: Int) -> PieceView? {
            PieceView(self, Placement(turn: simd_quatf(angle: Float(quarters) * .pi / 2, axis: SIMD3(0, 0, 1)) * p.turn, at: SIMD3(70, 45, p.height)), Overhead(focal: 660, distance: 300))
        }
        guard let own = view(a, 0) else { return false }
        return (0..<4).contains { q in view(b, q).map(own.isSame) ?? false }
    }

    /// The ways it comes to rest. It lands on some face of its convex hull and tips over, from one to the next, until its centre of gravity is
    /// above what it stands on. While it is shaken and pushed around it does so again and again, and ends up low more often than high.
    private static func restingPoses(_ corners: [SIMD3<Float>]) -> [Pose] {
        // Slightly shaken, because the many points in one plane would confuse the hull.
        var seen = Set<SIMD3<Int32>>(), points: [SIMD3<Float>] = [], random = SystemRandom(seed: 7)
        for c in corners where seen.insert(SIMD3<Int32>(c * 20, rounding: .toNearestOrAwayFromZero)).inserted {
            points.append(c + SIMD3(random.next(), random.next(), random.next()) * 0.005)
        }
        // Whatever rolls, like an axle, comes to rest somewhere. Now and then a piece also stays where it hardly can: a plate on its narrow side,
        // or a brick that leans on a stud below it.
        let sides = Hull.sides(points), rests = Hull.rests(sides, points), firm = min(0.35, 0.3 * (rests.map(\.lift).max() ?? 0)), steady = Hull.settled(rests, sides, points, firm: firm)
        let all = steady + rests.filter { r in r.lift >= 0.01 && r.lift < firm && !steady.contains { simd_dot($0.normal, r.normal) > 0.978 } }
        let depths = all.map { r in points.map { simd_dot($0, r.normal) }.max()! }, least = depths.min() ?? 0
        let weights = zip(all, depths).map { sqrt($0.chance) * exp((least - $1) / settling) }, sum = max(1e-9, weights.reduce(0, +))
        let out = zip(zip(all, depths), weights).map { r, weight -> Pose in
            let turn = Self.turnDown(r.0.normal)
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for p in points { let q = turn.act(p); low = simd_min(low, q); high = simd_max(high, q) }
            let room = SIMD2(high.x - low.x, high.y - low.y)
            // Where it stands firmly it may always be found, however rarely it gets there.
            return Pose(turn: turn, chance: max(weight / sum, r.0.lift >= Self.firmly ? 0.02 : 0), height: r.1, top: r.1 + high.z, size: SIMD2(room.max(), room.min()))
        }
        return out.filter { $0.chance > 0.012 }.sorted { $0.chance > $1.chance }.prefix(8).map { $0 }
    }

    /// How much higher the centre of gravity may be, in millimetres, for a side to be less likely by a factor of e. With this, the chances come
    /// closest to how 409 pieces on six tables really lay.
    private static let settling: Float = 0.6
    /// How far the centre of gravity has to be lifted, in millimetres, to tip over a piece that stands firmly.
    private static let firmly: Float = 0.5

    /// Turns a direction to point at the table.
    private static func turnDown(_ n: SIMD3<Float>) -> simd_quatf {
        n.z > 0.999 ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0)) * simd_quatf(from: n, to: SIMD3(0, 0, 1)) : simd_quatf(from: n, to: SIMD3(0, 0, -1))
    }
}

/// Always gives the same numbers, from -1 to 1.
struct SystemRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> Float {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Float(state >> 40) / Float(1 << 23) - 1
    }
}

enum Hull {
    /// Triangles of the convex hull, turning so that their normals point outwards. No four points may lie in one plane.
    static func faces(_ points: [SIMD3<Float>]) -> [SIMD3<Int>] {
        let p = points.map { SIMD3<Double>($0) }
        guard p.count >= 4 else { return [] }
        // Start with a fat tetrahedron.
        let a = p.indices.min { p[$0].x < p[$1].x }!, b = p.indices.max { simd_distance(p[$0], p[a]) < simd_distance(p[$1], p[a]) }!
        let c = p.indices.max { simd_length(simd_cross(p[$0] - p[a], p[b] - p[a])) < simd_length(simd_cross(p[$1] - p[a], p[b] - p[a])) }!
        let n = simd_cross(p[b] - p[a], p[c] - p[a]), d = p.indices.max { abs(simd_dot(p[$0] - p[a], n)) < abs(simd_dot(p[$1] - p[a], n)) }!
        guard Set([a, b, c, d]).count == 4 else { return [] }
        let inside = (p[a] + p[b] + p[c] + p[d]) / 4
        struct Face { var corners: SIMD3<Int>, normal: SIMD3<Double>, level: Double }
        func face(_ i: Int, _ j: Int, _ k: Int) -> Face { let n = simd_cross(p[j] - p[i], p[k] - p[i]); return Face(corners: SIMD3(i, j, k), normal: n, level: simd_dot(n, p[i])) }
        func outward(_ i: Int, _ j: Int, _ k: Int) -> Face { let f = face(i, j, k); return simd_dot(f.normal, inside) > f.level ? face(i, k, j) : f }
        var faces = [outward(a, b, c), outward(a, b, d), outward(a, c, d), outward(b, c, d)]
        for i in p.indices where i != a && i != b && i != c && i != d {
            var rest: [Face] = [], rim: Set<SIMD2<Int>> = []
            for f in faces {
                guard simd_dot(f.normal, p[i]) > f.level else { rest.append(f); continue }
                // The rim between what the new point sees and what it does not see gets connected to it.
                for e in [SIMD2(f.corners.x, f.corners.y), SIMD2(f.corners.y, f.corners.z), SIMD2(f.corners.z, f.corners.x)] where rim.remove(SIMD2(e.y, e.x)) == nil { rim.insert(e) }
            }
            guard !rim.isEmpty else { continue }
            faces = rest
            for e in rim.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) { faces.append(face(e.x, e.y, i)) }
        }
        return faces.map(\.corners)
    }

    /// A triangle of the hull, and its three neighbours: across its first side, which runs from its first to its second corner, and so on.
    struct Side {
        var corners: SIMD3<Int>, normal: SIMD3<Float>, area: Float
        /// Distance from the centre of gravity, and share of all directions in which it lies.
        var depth: Float, chance: Float
        var next = SIMD3<Int>(repeating: -1)
        /// How high the centre of gravity is lifted when the piece tips over each side.
        var pass = SIMD3<Float>(repeating: .infinity)
    }

    /// `points` are counted from the centre of gravity.
    static func sides(_ points: [SIMD3<Float>]) -> [Side] {
        var out = faces(points).map { f -> Side in
            let (a, b, c) = (points[f.x], points[f.y], points[f.z]), n = simd_cross(b - a, c - a), size = simd_length(n), normal = n / max(1e-9, size)
            return Side(corners: f, normal: normal, area: size / 2, depth: simd_dot(normal, a), chance: solidAngle(a, b, c) / (4 * .pi))
        }
        var owner: [SIMD2<Int>: (side: Int, edge: Int)] = [:]
        for (i, s) in out.enumerated() { for e in 0..<3 { owner[SIMD2(s.corners[e], s.corners[(e + 1) % 3])] = (i, e) } }
        for i in out.indices { for e in 0..<3 {
            let k = SIMD2(out[i].corners[e], out[i].corners[(e + 1) % 3])
            guard let j = owner[SIMD2(k.y, k.x)]?.side else { continue }
            out[i].next[e] = j
            // On the way it stands on the edge, unless its centre of gravity is beyond that already.
            let a = points[k.x], along = points[k.y] - a, foot = a - along * (simd_dot(a, along) / max(1e-9, simd_length_squared(along)))
            let axis = simd_cross(out[i].normal, out[j].normal), isBetween = simd_dot(simd_cross(out[i].normal, foot), axis) >= 0 && simd_dot(simd_cross(foot, out[j].normal), axis) >= 0
            out[i].pass[e] = max(out[i].depth, out[j].depth, isBetween ? simd_length(foot) : 0)
        } }
        return out
    }

    /// A face that carries the piece.
    struct Rest {
        var side: Int, normal: SIMD3<Float>, chance: Float
        /// How far the centre of gravity has to be lifted to tip over.
        var lift: Float
        /// Where that leads to, by the height of the lowest way there.
        var ways: [Int: Float]
    }

    /// Where it ends up from each face it may land on.
    static func rests(_ sides: [Side], _ points: [SIMD3<Float>]) -> [Rest] {
        let next = sides.indices.map { i -> Int in
            let s = sides[i], foot = s.normal * s.depth
            var best = i, most: Float = 0
            for e in 0..<3 where s.next[e] >= 0 && sides[s.next[e]].depth < s.depth {
                // How far the centre of gravity is beyond that side.
                let a = points[s.corners[e]], along = points[s.corners[(e + 1) % 3]] - a, beyond = simd_dot(foot - a, simd_cross(along, s.normal)) / max(1e-9, simd_length(along))
                if beyond > most { most = beyond; best = s.next[e] }
            }
            return best
        }
        // Each step leads further down, so there are no circles.
        let ends = sides.indices.map { i -> Int in var k = i; while next[k] != k { k = next[k] }; return k }
        var out: [Int: Rest] = [:]
        for i in sides.indices where ends[i] == i { out[i] = Rest(side: i, normal: sides[i].normal, chance: 0, lift: .infinity, ways: [:]) }
        for i in sides.indices {
            out[ends[i]]!.chance += sides[i].chance
            for e in 0..<3 where sides[i].next[e] >= 0 && ends[sides[i].next[e]] != ends[i] {
                let j = ends[sides[i].next[e]]
                out[ends[i]]!.ways[j] = min(out[ends[i]]!.ways[j] ?? .infinity, sides[i].pass[e])
            }
        }
        for i in out.keys { out[i]!.lift = (out[i]!.ways.values.min() ?? .infinity) - sides[i].depth }
        return out.values.sorted { $0.side < $1.side }
    }

    /// Passes the chance of whatever is not `firm` on to where it tips over to.
    static func settled(_ rests: [Rest], _ sides: [Side], _ points: [SIMD3<Float>], firm: Float) -> [Rest] {
        var left = Dictionary(uniqueKeysWithValues: rests.map { ($0.side, $0) })
        while left.count > 1, let weak = left.values.min(by: { ($0.lift, $0.side) < ($1.lift, $1.side) }), weak.lift < firm, let way = weak.ways.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            left[weak.side] = nil
            left[way.key]!.chance += weak.chance
            for (k, height) in weak.ways {
                left[k]!.ways[weak.side] = nil
                guard k != way.key else { continue }
                // From now on the way leads through what is left.
                let through = max(height, way.value)
                left[k]!.ways[way.key] = min(left[k]!.ways[way.key] ?? .infinity, through)
                left[way.key]!.ways[k] = min(left[way.key]!.ways[k] ?? .infinity, through)
                left[k]!.lift = left[k]!.ways.values.min()! - sides[k].depth
            }
            left[way.key]!.lift = (left[way.key]!.ways.values.min() ?? .infinity) - sides[way.key].depth
        }
        // Splinters of a large face lean a little; all of it together sets the direction.
        return left.values.map { r in
            var r = r
            let flat = sides.filter { simd_dot($0.normal, r.normal) > 0.9995 }.reduce(SIMD3<Float>.zero) { $0 + $1.normal * $1.area }
            if simd_length(flat) > 0 { r.normal = simd_normalize(flat) }
            return r
        }
    }

    /// Of a triangle seen from the origin.
    private static func solidAngle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
        let below = la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb
        let v = 2 * atan2(abs(simd_dot(a, simd_cross(b, c))), below)
        return v < 0 ? v + 2 * .pi : v
    }
}
