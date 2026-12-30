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
        /// Share of those that look almost like this from above, whichever of its sides that is. A pin that rolls comes to rest on one of many, and
        /// each of them is rare by itself.
        public fileprivate(set) var alike: Float = 0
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
    /// Something is printed on it, and only its form is known.
    public let isPrinted: Bool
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
    /// Whether it is part of a rounded surface. There, shiny plastic mirrors lamps with edges as sharp as those of the piece itself.
    let isRounded: [Bool]
    public private(set) var poses: [Pose]
    private let fronts = Kept<Int, Front>()
    /// Largest distance from the middle.
    let radius: Float
    /// How much it covers at most, in square millimetres.
    var spread: Float { poses.map { $0.size.x * $0.size.y }.max() ?? 0 }

    public init?(title: String, mesh: Mesh, isClear: Bool = false, isPrinted: Bool = false) {
        guard mesh.corners.count >= 12 else { return nil }
        let plain = mesh.edges.count / 2, mesh = mesh.withDents()
        self.title = title
        self.isClear = isClear
        self.isPrinted = isPrinted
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
        isRounded = Self.rounded(corners, normals, edges)
        radius = corners.map { simd_length($0) }.max()!
        poses = []
        for p in Self.restingPoses(corners) {
            if let k = poses.firstIndex(where: { isSame($0, p) }) { poses[k].chance += p.chance } else { poses.append(p) }
        }
        for k in poses.indices { poses[k].alike = min(1, poses.indices.reduce(0) { $1 == k || isAlike(poses[k], poses[$1]) ? $0 + poses[$1].chance : $0 }) }
        poses = Array(poses.filter { $0.chance > 0.012 }.sorted { $0.chance > $1.chance }.prefix(8))
        for k in poses.indices {
            guard let v = PieceView(self, Placement(turn: poses[k].turn, at: SIMD3(0, 0, poses[k].height)), Overhead(focal: 660, distance: 300)) else { continue }
            poses[k].askew = Float(v.outline.filter { min(abs($0.normal.x), abs($0.normal.y)) > 0.2 }.count) / Float(max(1, v.outline.count))
        }
    }

    /// What can be seen of a part from above when it lies on one of its sides, wherever that is on the table: some of its triangles, and some of its
    /// edges. Most of the others are inside it or below it.
    struct Front: Sendable { let triangles: [Int32], corners: [SIMD3<Float>], edges: [Int] }

    func front(_ pose: Int) -> Front {
        fronts[pose, {
            let p = poses[pose], turn = simd_float3x3(p.turn), camera = Overhead(focal: 1200, distance: 300), all = corners.map { turn * $0 }, ends = edges.map { turn * $0 }
            var isSeen = [Bool](repeating: false, count: normals.count), isEdgeSeen = [Bool](repeating: isClear, count: edges.count / 2)
            // From straight above to as far aside as a camera sees, all around.
            for (away, count) in [(Float(0), 1), (70, 5), (140, 7), (210, 9)] { for k in 0..<count {
                let way = Float(k) * 2 * .pi / Float(count), at = SIMD3(away * cos(way), away * sin(way), p.height)
                func project(_ c: SIMD3<Float>) -> SIMD3<Float> { let q = c + at, s = camera(q); return SIMD3(s.x, s.y, q.z) }
                var points = all.map(project), low = SIMD3<Float>(repeating: .infinity), high = -low
                for c in points { low = simd_min(low, c); high = simd_max(high, c) }
                low = low.rounded(.down) - 2; high = high.rounded(.up) + 2; low.z = 0
                let w = Int(high.x - low.x), h = Int(high.y - low.y)
                guard w < 2400, h < 2400 else { continue }
                for i in points.indices { points[i] -= low }
                var raster = Raster(width: w, height: h)
                raster.draw(points)
                for t in raster.triangle where t >= 0 { isSeen[Int(t)] = true }
                for e in isEdgeSeen.indices where !isEdgeSeen[e] {
                    let a = project(ends[2 * e]) - low, b = project(ends[2 * e + 1]) - low, steps = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y))))
                    isEdgeSeen[e] = (0..<steps).contains { i in
                        let c = a + (b - a) * ((Float(i) + 0.5) / Float(steps)), x = Int(c.x), y = Int(c.y)
                        return (y - 1...y + 1).contains { v in (x - 1...x + 1).contains { u in raster.nearness[v * w + u] < c.z + 0.3 } }
                    }
                }
            } }
            let seen = isSeen.indices.filter { isSeen[$0] }
            return Front(triangles: seen.map(Int32.init), corners: seen.flatMap { [corners[3 * $0], corners[3 * $0 + 1], corners[3 * $0 + 2]] }, edges: isEdgeSeen.indices.filter { isEdgeSeen[$0] })
        }]
    }

    /// Which triangles go over into another one at an angle, but without an edge.
    private static func rounded(_ corners: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ edges: [SIMD3<Float>]) -> [Bool] {
        func side(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> [SIMD3<Int32>] {
            let p = SIMD3<Int32>(a * 50, rounding: .toNearestOrAwayFromZero), q = SIMD3<Int32>(b * 50, rounding: .toNearestOrAwayFromZero)
            return (p.x, p.y, p.z) < (q.x, q.y, q.z) ? [p, q] : [q, p]
        }
        let sharp = Set(stride(from: 0, to: edges.count, by: 2).map { side(edges[$0], edges[$0 + 1]) })
        var first: [[SIMD3<Int32>]: Int] = [:], out = [Bool](repeating: false, count: normals.count)
        for t in normals.indices { for e in 0..<3 {
            let s = side(corners[3 * t + e], corners[3 * t + (e + 1) % 3])
            guard s[0] != s[1], !sharp.contains(s) else { continue }
            guard let o = first[s] else { first[s] = t; continue }
            // Some triangles of a part face the wrong way.
            let along = abs(simd_dot(normals[t], normals[o]))
            if along < 0.9995, along > 0.6 { out[t] = true; out[o] = true }
        } }
        return out
    }

    /// Whether the part looks almost the same from above on two of its sides, however it is turned: it covers the same, and most lines on it are in
    /// the same places.
    private func isAlike(_ a: Pose, _ b: Pose) -> Bool {
        guard simd_reduce_max(simd_abs(a.size - b.size)) < 1.2, abs(a.top - b.top) < 1, abs(a.height - b.height) < 1 else { return false }
        func view(_ p: Pose, _ yaw: Float) -> (all: PieceView, patch: Patch)? {
            PieceView(self, Placement(turn: simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) * p.turn, at: SIMD3(0, 0, p.height)), Overhead(focal: 1000, distance: 300)).flatMap { v in
                Patch(corner: SIMD2<Int32>(v.corner), width: v.width, height: v.height, isIn: v.triangles.map { $0 >= 0 }).map { (v, $0) }
            }
        }
        func shares(_ a: (all: PieceView, patch: Patch), _ b: (all: PieceView, patch: Patch)) -> Bool {
            let lines = (a.all.outline + a.all.inner).filter { $0.strength > 0.3 }, shift = b.patch.middle - a.patch.middle
            return lines.count { b.all.hasLine(near: $0.at + shift, reach: 2) } > lines.count * 9 / 10
        }
        guard let own = view(a, 0), let other = view(b, 0) else { return false }
        // Long ones can only lie one way or the other, round ones have to be tried all around. Pictures have y pointing down.
        let turns = own.patch.form.x > 0.15 ? [0, .pi] : (0..<16).map { Float($0) * .pi / 8 }
        return turns.contains { t in view(b, other.patch.turn - own.patch.turn + t).map { own.patch.likeness($0.patch) > 0.92 && shares(own, $0) && shares($0, own) } ?? false }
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
        let rim = Set(sides.flatMap { [$0.corners.x, $0.corners.y, $0.corners.z] }).sorted().map { points[$0] }
        let out = zip(zip(all, depths), weights).map { r, weight -> Pose in
            let turn = Self.straightened(Self.turnDown(r.0.normal), rim)
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for p in points { let q = turn.act(p); low = simd_min(low, q); high = simd_max(high, q) }
            let room = SIMD2(high.x - low.x, high.y - low.y)
            // Where it stands firmly it may always be found, however rarely it gets there.
            return Pose(turn: turn, chance: max(weight / sum, r.0.lift >= Self.firmly ? 0.02 : 0), height: r.1, top: r.1 + high.z, size: SIMD2(room.max(), room.min()))
        }
        return out.filter { $0.chance > 0.002 }.sorted { $0.chance > $1.chance }
    }

    /// How much higher the centre of gravity may be, in millimetres, for a side to be less likely by a factor of e. With this, the chances come
    /// closest to how 409 pieces on six tables really lay.
    private static let settling: Float = 0.6
    /// How far the centre of gravity has to be lifted, in millimetres, to tip over a piece that stands firmly.
    private static let firmly: Float = 0.5

    /// Turns a piece that lies askew until its long side runs along or across: what has rolled lies in any direction, and only so its sides can be
    /// compared. `rim` are the points that it can stand on.
    private static func straightened(_ turn: simd_quatf, _ rim: [SIMD3<Float>]) -> simd_quatf {
        let flat = rim.map { let q = turn.act($0); return SIMD2(q.x, q.y) }
        /// Room that it takes up.
        func room(_ a: Float) -> Float {
            let c = cos(a), s = sin(a)
            var low = SIMD2<Float>(repeating: .infinity), high = -low
            for p in flat { let q = SIMD2(c * p.x - s * p.y, s * p.x + c * p.y); low = simd_min(low, q); high = simd_max(high, q) }
            return (high.x - low.x) * (high.y - low.y)
        }
        let best = (1..<90).map { Float($0) * .pi / 180 }.map { (angle: $0, room: room($0)) }.min { $0.room < $1.room }!
        return best.room < 0.97 * room(0) ? simd_quatf(angle: best.angle, axis: SIMD3(0, 0, 1)) * turn : turn
    }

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
