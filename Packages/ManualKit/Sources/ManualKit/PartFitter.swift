import BrickParts
import Foundation
import simd

/// A drawing made ready for laying parts over it.
final class FitPlate: @unchecked Sendable {
    /// Directions of lines are told apart in steps of this many to the half turn.
    static let bins = 16
    /// What a line counts right at its place, next to it, and two pixels away; the map has half the resolution of the drawing.
    private static let full: UInt8 = 3

    let lines: LineMap
    let camera: DrawingCamera
    let width: Int, height: Int
    /// For every bin, how close a line of that direction is.
    private let maps: [UInt8]

    init(_ lines: LineMap, camera: DrawingCamera) {
        self.lines = lines; self.camera = camera
        width = lines.width / 2 + 1; height = lines.height / 2 + 1
        let w = width, h = height, size = w * h
        var maps = [UInt8](repeating: 0, count: size * Self.bins)
        maps.withUnsafeMutableBufferPointer { m in
            for p in lines.points {
                let t = Self.bin(p.along), x = Int(p.at.x / 2), y = Int(p.at.y / 2)
                // A line also counts for the next direction if it is close to it.
                let k = Int(t), next = t - Float(k) > 0.5 ? (k + 1) % Self.bins : (k + Self.bins - 1) % Self.bins
                for b in [k, next] {
                    for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) {
                        let v = Self.full - UInt8(abs(xx - x) + abs(yy - y)), i = b * size + yy * w + xx
                        if m[i] < v { m[i] = v }
                    } }
                }
            }
        }
        self.maps = maps
    }

    /// Direction in bins, from 0 up to `bins`.
    @inline(__always) static func bin(_ v: SIMD2<Float>) -> Float {
        var t = atan2(v.y, v.x) / .pi
        if t < 0 { t += 1 }
        return min(Float(bins) - 0.001, t * Float(bins))
    }

    struct Spot: Sendable { var sight: Int, at: SIMD2<Float>, zoom: Float, score: Float }

    /// The places within `area` where the middle of a part may lie, going by some of its lines. `least` is the share of lines that must show.
    /// Of several places less than `apart` pixels from each other only the best is kept.
    /// With `fill`, which says for each kind of side where the drawing shows it in the right colour (2 is yes, 1 perhaps), the sides count as much as half the lines.
    func search(_ sights: [PartSight], in area: PixelRect, zooms: ClosedRange<Float>, fill: [[UInt8]]? = nil, least: Float, limit: Int, apart: Float = 7) -> [Spot] {
        var out: [Spot] = []
        let w = width, h = height, size = w * h, tile = camera.nearness == 0 ? 4000 : 48
        let x0 = max(0, area.x / 2), y0 = max(0, area.y / 2), x1 = min(w, area.maxX / 2 + 1), y1 = min(h, area.maxY / 2 + 1)
        guard x1 > x0, y1 > y0 else { return [] }
        for (n, sight) in sights.enumerated() where sight.sparse.count >= 8 {
            let reach = sight.sparse.map { simd_length(camera.axes * $0.at) }.max() ?? 1
            // At the ends of the part two pixels more or less do not matter.
            let half = 2.5 / max(8, reach), span = zooms.upperBound - zooms.lowerBound, count = max(1, Int((span / (2 * half)).rounded(.up)))
            let samples = sight.sparse.prefix(56), inside = fill == nil ? [] : sight.inside, top = Float(samples.count) * Float(Self.full) + Float(inside.count) * 2
            for z in 0..<count {
                let zoom = zooms.lowerBound + span * (Float(z) + 0.5) / Float(count)
                for ty in stride(from: y0, to: y1, by: tile) { for tx in stride(from: x0, to: x1, by: tile) {
                    let ex = min(x1, tx + tile), ey = min(y1, ty + tile), tw = ex - tx, th = ey - ty, middle = SIMD2(Float(tx + ex), Float(ty + ey))
                    var sum = [UInt8](repeating: 0, count: tw * th)
                    maps.withUnsafeBufferPointer { m in sum.withUnsafeMutableBufferPointer { s in
                        for p in samples {
                            let q = camera.place(p.at, from: middle, zoom: zoom), b = Int(Self.bin(camera.direction(p.along, at: q)))
                            let dx = Int(((q.x - middle.x) / 2).rounded()), dy = Int(((q.y - middle.y) / 2).rounded())
                            let from = max(0, -(tx + dx)), to = min(tw, w - tx - dx)
                            guard from < to else { continue }
                            for y in max(0, -(ty + dy))..<max(max(0, -(ty + dy)), min(th, h - ty - dy)) {
                                let row = m.baseAddress! + (b * size + (ty + y + dy) * w + tx + dx), line = s.baseAddress! + y * tw
                                for x in from..<to { line[x] &+= row[x] }
                            }
                        }
                        if let fill { for p in inside {
                            let q = camera.place(p.at, from: middle, zoom: zoom), dx = Int(((q.x - middle.x) / 2).rounded()), dy = Int(((q.y - middle.y) / 2).rounded())
                            let from = max(0, -(tx + dx)), to = min(tw, w - tx - dx)
                            guard from < to else { continue }
                            fill[Int(p.kind)].withUnsafeBufferPointer { f in
                                for y in max(0, -(ty + dy))..<max(max(0, -(ty + dy)), min(th, h - ty - dy)) {
                                    let row = f.baseAddress! + ((ty + y + dy) * w + tx + dx), line = s.baseAddress! + y * tw
                                    for x in from..<to { line[x] &+= row[x] }
                                }
                            }
                        } }
                        let bar = UInt8(min(254, max(1, least * top)))
                        for y in 0..<th { for x in 0..<tw {
                            let v = s[y * tw + x]
                            guard v >= bar else { continue }
                            var isTop = true
                            for yy in max(0, y - 1)...min(th - 1, y + 1) { for xx in max(0, x - 1)...min(tw - 1, x + 1) {
                                let o = s[yy * tw + xx]
                                if o > v || o == v && (yy, xx) < (y, x) { isTop = false }
                            } }
                            if isTop { out.append(Spot(sight: n, at: SIMD2(Float(2 * (tx + x)) + 1, Float(2 * (ty + y)) + 1), zoom: zoom, score: Float(v) / top)) }
                        } }
                    } }
                } }
            }
        }
        // The same place at several zooms counts once.
        out.sort { ($0.score, -$0.at.x, -$0.at.y) > ($1.score, -$1.at.x, -$1.at.y) }
        var kept: [Spot] = []
        for s in out {
            if kept.count >= limit { break }
            if !kept.contains(where: { $0.sight == s.sight && simd_distance($0.at, s.at) < apart }) { kept.append(s) }
        }
        return kept
    }

    /// A part lying exactly on the lines of the drawing.
    struct Fit: Sendable {
        var sight: Int
        /// Where the middle of the part's box shows up, and how much larger than usual it is drawn there.
        var at: SIMD2<Float>, zoom: Float
        /// Share of its lines that are drawn, and how far off those are on average, in pixels.
        var share: Float = 0, off: Float = 0
    }

    /// Moves a part until its lines lie on drawn ones. `isSeen` tells for a point of a line and the direction across it whether the part shows there at all.
    func refined(_ s: Spot, _ sight: PartSight, usual zoom: Float, slack: Float = 0.03, isSeen: ((SIMD2<Float>, SIMD2<Float>) -> Bool)? = nil) -> Fit {
        var f = Fit(sight: s.sight, at: s.at, zoom: s.zoom)
        let step = max(1, sight.samples.count / 220), some = stride(from: 0, to: sight.samples.count, by: step).map { sight.samples[$0] }
        for round in 0..<6 {
            let reach: Float = round == 0 ? 4.5 : round < 3 ? 3 : 1.8
            // The size is known quite well from everything around.
            var m = simd_float3x3(diagonal: SIMD3(1e-3, 1e-3, 1 / (slack * slack))), r = SIMD3(0, 0, (zoom - f.zoom) / (slack * slack)), hits = 0, off: Float = 0, asked = 0
            for x in some {
                let q = camera.place(x.at, from: f.at, zoom: f.zoom), v = simd_normalize(camera.direction(x.along, at: q))
                if let isSeen, !isSeen(q, SIMD2(-v.y, v.x)) { continue }
                asked += 1
                guard let o = lines.offset(from: q, along: v, reach: reach) else { continue }
                let left = SIMD2(-v.y, v.x), row = SIMD3(left.x, left.y, simd_dot(left, camera.axes * x.at)), trust = 1 / (1 + o * o)
                m += simd_float3x3(row * row.x * trust, row * row.y * trust, row * row.z * trust); r += row * o * trust
                hits += 1; off += o * o
            }
            f.share = Float(hits) / Float(max(1, asked)); f.off = (off / Float(max(1, hits))).squareRoot()
            guard hits > 8 else { return f }
            let d = m.inverse * r
            f.at += SIMD2(d.x, d.y); f.zoom += d.z
        }
        return f
    }
}
