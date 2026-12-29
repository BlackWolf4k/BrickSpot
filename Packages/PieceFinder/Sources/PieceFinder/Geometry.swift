import Foundation
import simd

/// The camera above the table. The table is z = 0, in millimetres; x points right in the picture, y up, z towards the camera.
public struct TableCamera: Sendable, Equatable {
    /// Distance of the picture plane, in pixels.
    public var focal: Float
    /// The pixel the camera looks at straight ahead.
    public var center: SIMD2<Float>
    /// Unit vector of the table's upward direction, seen from the camera: x right, y down, z ahead. Straight down is (0, 0, -1).
    public var up: SIMD3<Float>
    /// Height above the table in millimetres.
    public var distance: Float

    public init(focal: Float, center: SIMD2<Float>, up: SIMD3<Float> = SIMD3(0, 0, -1), distance: Float) {
        self.focal = focal; self.center = center; self.up = up; self.distance = distance
    }

    /// The main camera of an iPhone sees like a 26 mm lens on a classic camera. That is said of its whole picture, which is 4 : 3; from wide
    /// pictures only a strip is missing at the top and at the bottom.
    public static func focal(width: Int, height: Int, equivalent: Float = 26) -> Float {
        let w = Float(max(width, height)), h = max(Float(min(width, height)), w * 0.75)
        return sqrt(w * w + h * h) * equivalent / 43.27
    }

    /// Pixels per millimetre on the table right below the camera.
    public var scale: Float { focal / distance }
    /// Degrees away from looking straight down.
    public var tilt: Float { acos(min(1, -up.z)) * 180 / .pi }

    /// Turns directions as this camera sees them into those of a camera that looks straight down.
    var straighten: simd_quatf { simd_quatf(from: up, to: SIMD3(0, 0, -1)) }
}

/// Finds out how the camera stands from the studs in the picture, which always have the same size and distance.
public struct Calibration: Sendable {
    struct Circle { var at: SIMD2<Float>, radius: Float, score: Float }
    /// Two neighbouring studs: where they are, and the pixels per millimetre there.
    struct Pair { var at: SIMD2<Float>, scale: Float, weight: Float }

    public let camera: TableCamera
    public let pairCount: Int
    let pairs: [Pair]
    /// How many more there are than would lie like that by chance, compared with how much chance varies. Usually it is 5 to 15, but on a pile of
    /// black bricks, whose studs can hardly be seen, chance alone may bring more.
    let clarity: Float
    var isClear: Bool { clarity > 4 }
    var isLikely: Bool { clarity > 1.7 }

    static let studRadius: Float = 2.4, spacing: Float = 8

    /// `known` is what the camera is expected to be like; its height and tilt may be completely wrong.
    public init?(_ scene: TableScene, focal: Float? = nil) { self.init(EdgeMap(scene), focal: focal) }

    init?(_ edges: EdgeMap, focal: Float?) {
        let w = edges.width, h = edges.height, f = focal ?? TableCamera.focal(width: w, height: h), center = SIMD2(Float(w), Float(h)) / 2
        // From very close to very far; neighbouring steps overlap.
        let scales = (0..<44).map { 2.2 * pow(1.032, Float($0)) }
        let rings = Parallel.map(scales.count) { Self.circles(edges, radius: Self.studRadius * scales[$0]) }
        // At the right scale far more circles have a neighbour at the right distance than at distances where there is none in a grid of studs.
        let counts = scales.indices.map { k -> (more: Float, chance: Float) in
            func count(_ from: Float, _ to: Float) -> Float { Self.weight(rings[k], from: from * scales[k], to: to * scales[k]) * 12.8 / (to * to - from * from) }
            let chance = max(count(5.6, 7), count(9, 10.4))
            return (count(7.6, 8.4) - chance, chance)
        }
        guard let best = counts.indices.max(by: { counts[$0].more < counts[$1].more }), counts[best].more > 6 else { return nil }
        clarity = counts[best].more / (counts[best].chance + 1).squareRoot()
        // The same pair shows up at neighbouring scales, too.
        let near = Array(max(0, best - 3)...min(scales.count - 1, best + 3))
        var all = Parallel.map(near.count) { Self.pairs(rings[near[$0]], scale: scales[near[$0]]) }.flatMap { $0 }
        all.sort { $0.weight > $1.weight }
        var kept: [Pair] = []
        for p in all where !kept.contains(where: { simd_distance($0.at, p.at) < 3 }) { kept.append(p) }
        // Pixels per millimetre change evenly across a flat table. Studs at different heights scatter around that.
        var fit = SIMD3<Float>(scales[best], 0, 0)
        for round in 0..<12 {
            var a = simd_float3x3(diagonal: SIMD3(1e-3, 2, 2)), b = SIMD3<Float>(1e-3 * fit.x, 0, 0)
            for p in kept {
                let q = SIMD3(1, (p.at.x - center.x) / f, (p.at.y - center.y) / f), miss = (p.scale - simd_dot(fit, q)) / fit.x, width: Float = round < 4 ? 0.06 : 0.03
                let weight = p.weight * max(0, 1 - miss * miss / (width * width))
                a += simd_float3x3(q * q.x, q * q.y, q * q.z) * weight
                b += q * p.scale * weight
            }
            guard abs(a.determinant) > 1e-9 else { return nil }
            fit = a.inverse * b
        }
        let good = kept.filter { p in abs(p.scale / simd_dot(fit, SIMD3(1, (p.at.x - center.x) / f, (p.at.y - center.y) / f)) - 1) < 0.03 }
        guard good.count >= 6 else { return nil }
        // From the change of scale to the plane of the studs: scale = normal · ray / distance · focal.
        let plane = SIMD3(fit.y, fit.z, fit.x) / f, size = simd_length(plane)
        // Most studs are on plates, about 5 mm up.
        camera = TableCamera(focal: f, center: center, up: -plane / size, distance: 1 / size + 5)
        pairs = good
        pairCount = good.count
    }

    /// Of all pairs of circles with a distance in the given range.
    private static func weight(_ circles: [Circle], from low: Float, to high: Float) -> Float {
        let sorted = circles.sorted { $0.at.x < $1.at.x }
        var sum: Float = 0
        for i in sorted.indices {
            var j = i + 1
            while j < sorted.count, sorted[j].at.x - sorted[i].at.x < high {
                let d = simd_distance(sorted[i].at, sorted[j].at)
                if d > low, d < high { sum += sorted[i].score * sorted[j].score }
                j += 1
            }
        }
        return sum
    }

    /// Every edge points at the middle of the circle it may belong to.
    private static func circles(_ e: EdgeMap, radius r: Float) -> [Circle] {
        let w = e.width, h = e.height, cw = w / 2, ch = h / 2
        var votes = Plane(width: cw, height: ch)
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let i = y * w + x, s = e.strength[i]
            guard s > 0.03 else { continue }
            let d = e.direction[i], weight = min(1, s / 0.12), p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
            for q in [p + d * r, p - d * r] {
                let cx = Int(q.x / 2), cy = Int(q.y / 2)
                if cx >= 0, cy >= 0, cx < cw, cy < ch { votes.values[cy * cw + cx] += weight }
            }
        } }
        votes = votes.softened(1)
        // An ideal circle gives one vote per pixel of its rim, thicker lines more.
        let full = 2 * Float.pi * r * 0.25
        var out: [Circle] = []
        for y in 2..<(ch - 2) { for x in 2..<(cw - 2) {
            let v = votes[x, y]
            guard v > 0.42 * full else { continue }
            var isPeak = true
            for b in -2...2 { for a in -2...2 where (a, b) != (0, 0) && (votes[x + a, y + b] > v || (votes[x + a, y + b] == v && (b, a) < (0, 0))) { isPeak = false } }
            guard isPeak else { continue }
            // Between the cells.
            func shift(_ a: Float, _ b: Float, _ c: Float) -> Float { let d = a - 2 * b + c; return d < 0 ? max(-0.5, min(0.5, (a - c) / (2 * d))) : 0 }
            let at = SIMD2(Float(x) + 0.5 + shift(votes[x - 1, y], v, votes[x + 1, y]), Float(y) + 0.5 + shift(votes[x, y - 1], v, votes[x, y + 1])) * 2
            out.append(Circle(at: at, radius: r, score: min(1.5, v / full)))
        } }
        return out
    }

    private static func pairs(_ circles: [Circle], scale: Float) -> [Pair] {
        let sorted = circles.sorted { $0.at.x < $1.at.x }, far = spacing * scale * 1.05, near = spacing * scale * 0.95, cell = Float(16), slack = 0.45 * scale
        var grid: [SIMD2<Int32>: [Int]] = [:]
        for (i, c) in sorted.enumerated() { grid[SIMD2<Int32>(c.at / cell, rounding: .down), default: []].append(i) }
        /// How well a circle sits at the given place.
        func support(_ p: SIMD2<Float>) -> Float {
            let c = SIMD2<Int32>(p / cell, rounding: .down)
            var best: Float = 0
            for b in -1...1 { for a in -1...1 { for i in grid[c &+ SIMD2(Int32(a), Int32(b))] ?? [] {
                let miss = simd_distance(sorted[i].at, p) / slack
                if miss < 1 { best = max(best, sorted[i].score * (1 - miss * miss)) }
            } } }
            return best
        }
        var out: [Pair] = []
        for i in sorted.indices {
            var j = i + 1
            while j < sorted.count, sorted[j].at.x - sorted[i].at.x < far {
                let d = simd_distance(sorted[i].at, sorted[j].at)
                if d > near, d < far {
                    // By chance two circles often have the right distance; studs in a grid have more neighbours at the right places.
                    let a = sorted[i].at, b = sorted[j].at, e = b - a, side = SIMD2(-e.y, e.x)
                    let row = max(support(a - e), support(b + e)), squares = max(min(support(a + side), support(b + side)), min(support(a - side), support(b - side)))
                    let extra = max(row, squares)
                    if extra > 0.2 { out.append(Pair(at: (a + b) / 2, scale: d / spacing, weight: sorted[i].score * sorted[j].score * extra * (row > 0.2 && squares > 0.2 ? 2 : 1))) }
                }
                j += 1
            }
        }
        return out
    }
}
