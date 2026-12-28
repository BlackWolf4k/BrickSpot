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
        public let chance: Float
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
        poses = Self.restingPoses(corners)
        for k in poses.indices {
            guard let v = PieceView(self, Placement(turn: poses[k].turn, at: SIMD3(0, 0, poses[k].height)), Overhead(focal: 660, distance: 300)) else { continue }
            poses[k].askew = Float(v.outline.filter { min(abs($0.normal.x), abs($0.normal.y)) > 0.2 }.count) / Float(max(1, v.outline.count))
        }
    }

    /// The faces of the convex hull that carry the centre of gravity.
    private static func restingPoses(_ corners: [SIMD3<Float>]) -> [Pose] {
        // Slightly shaken, because the many points in one plane would confuse the hull.
        var seen = Set<SIMD3<Int32>>(), points: [SIMD3<Float>] = [], random = SystemRandom(seed: 7)
        for c in corners where seen.insert(SIMD3<Int32>(c * 20, rounding: .toNearestOrAwayFromZero)).inserted {
            points.append(c + SIMD3(random.next(), random.next(), random.next()) * 0.005)
        }
        struct Side { var normal: SIMD3<Float>, area: Float, chance: Float }
        var sides: [Side] = []
        // The largest faces set the direction; splinters along their rims belong to them.
        let faces = Hull.faces(points).map { f -> Side in
            let (a, b, c) = (points[f.x], points[f.y], points[f.z]), n = simd_cross(b - a, c - a), size = simd_length(n)
            return Side(normal: n / max(1e-9, size), area: size / 2, chance: Self.solidAngle(a, b, c) / (4 * .pi))
        }.sorted { $0.area > $1.area }
        for f in faces where f.area > 1e-5 {
            if let k = sides.firstIndex(where: { simd_dot($0.normal, f.normal) > 0.985 }) {
                if simd_dot(sides[k].normal, f.normal) > 0.9995 { sides[k].normal = simd_normalize(sides[k].normal * sides[k].area + f.normal * f.area); sides[k].area += f.area }
                sides[k].chance += f.chance
            } else { sides.append(Side(normal: f.normal, area: f.area, chance: f.chance)) }
        }
        var found: [(pose: Pose, lift: Float)] = []
        for s in sides {
            let depth = points.map { simd_dot($0, s.normal) }.max()!, turn = Self.turnDown(s.normal)
            // Where the centre of gravity presses on the table has to be inside of what touches it.
            let touching = points.filter { simd_dot($0, s.normal) > depth - 0.06 }.map { v -> SIMD2<Float> in let q = turn.act(v); return SIMD2(q.x, q.y) }
            let spare = Hull.margin(touching)
            guard spare > 0.05 else { continue }
            // How far the piece has to be lifted to tip over.
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for p in points { let q = turn.act(p); low = simd_min(low, q); high = simd_max(high, q) }
            let room = SIMD2(high.x - low.x, high.y - low.y)
            found.append((Pose(turn: turn, chance: s.chance, height: depth, top: depth + high.z, size: SIMD2(room.max(), room.min())), sqrt(spare * spare + depth * depth) - depth))
        }
        // Tiles on their thin edge fall over at the slightest touch. Axles and the like roll, but come to rest somewhere.
        let firm = min(0.35, 0.3 * (found.map(\.lift).max() ?? 0)), out = found.filter { $0.lift > firm }.map(\.pose)
        let all = max(1e-6, out.reduce(0) { $0 + $1.chance })
        return out.map { Pose(turn: $0.turn, chance: $0.chance / all, height: $0.height, top: $0.top, size: $0.size) }.filter { $0.chance > 0.012 }.sorted { $0.chance > $1.chance }.prefix(8).map { $0 }
    }

    /// Turns a direction to point at the table.
    private static func turnDown(_ n: SIMD3<Float>) -> simd_quatf {
        n.z > 0.999 ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0)) * simd_quatf(from: n, to: SIMD3(0, 0, 1)) : simd_quatf(from: n, to: SIMD3(0, 0, -1))
    }

    /// Of a triangle seen from the origin.
    private static func solidAngle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
        let below = la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb
        let v = 2 * atan2(abs(simd_dot(a, simd_cross(b, c))), below)
        return v < 0 ? v + 2 * .pi : v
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

    /// How far the origin is inside the convex outline of the points; negative when it is outside.
    static func margin(_ p: [SIMD2<Float>]) -> Float {
        let s = p.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ v: [SIMD2<Float>]) -> [SIMD2<Float>] {
            var h: [SIMD2<Float>] = []
            for q in v {
                while h.count >= 2, simd_cross(h[h.count - 1] - h[h.count - 2], q - h[h.count - 2]).z <= 1e-6 { h.removeLast() }
                h.append(q)
            }
            return h
        }
        let ring = half(s).dropLast() + half(s.reversed()).dropLast()
        guard ring.count >= 3 else { return -1 }
        let r = Array(ring)
        return r.indices.map { i in let a = r[i], b = r[(i + 1) % r.count], e = b - a; return (e.x * -a.y - e.y * -a.x) / max(1e-6, simd_length(e)) }.min()!
    }
}
