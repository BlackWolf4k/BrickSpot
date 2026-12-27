import Foundation
import simd

/// Where the pixels of a photo are in a frame of the live picture. Both show the same table, but cameras use different parts of their
/// sensor for photos and for live pictures.
public struct PhotoMapping: Sendable {
    /// Maps the photo's (x, y, 1) to the frame.
    public private(set) var matrix: simd_float3x3
    /// Share of the photo's lines that meet one in the frame.
    public private(set) var quality: Float = 0

    public func callAsFunction(_ p: SIMD2<Float>) -> SIMD2<Float> { let q = matrix * SIMD3(p, 1); return SIMD2(q.x, q.y) }

    public init?(photo: Photo, frame: Photo) {
        // About 700 pixels wide is plenty, because many lines take part.
        func small(_ p: Photo) -> (Photo, Float) { var q = p, k: Float = 1; while q.width > 1000 { q = q.halved(); k *= 2 }; return (q, k) }
        let (a, ka) = small(photo), (b, kb) = small(frame)
        let maps = Parallel.map(2) { k -> (EdgeMap, [Float]) in let e = EdgeMap(TableScene(k == 0 ? a : b)); return (e, SearchScene.lines(e)) }
        let points = Self.points(maps[0].0, maps[0].1), target = maps[1]
        guard points.count > 150 else { return nil }
        // First roughly, in blocks of four pixels: how large, and how far off.
        let w = target.0.width / 4, h = target.0.height / 4
        var near = [Float](repeating: 0, count: w * h)
        for y in 0..<(h * 4) { for x in 0..<(w * 4) { near[y / 4 * w + x / 4] = max(near[y / 4 * w + x / 4], target.1[y * target.0.width + x]) } }
        let soft = Plane(width: w, height: h, values: near).softened(1).values, start = Float(b.width) / Float(a.width), middle = SIMD2(Float(a.width), Float(a.height)) / 2, aim = SIMD2(Float(b.width), Float(b.height)) / 2
        /// Best shift, in blocks, for one size of the photo.
        @Sendable func best(_ size: SIMD2<Float>, around c: SIMD2<Int>, _ reach: Int) -> (score: Float, shift: SIMD2<Int>) {
            let places = points.map { ($0.at - middle) * size / 4 + aim / 4 }
            var top: (Float, SIMD2<Int>) = (0, c)
            for dy in c.y - reach...c.y + reach { for dx in c.x - reach...c.x + reach {
                var sum: Float = 0
                for p in places { let x = Int(p.x) + dx, y = Int(p.y) + dy; if x >= 0, y >= 0, x < w, y < h { sum += soft[y * w + x] } }
                if sum > top.0 { top = (sum, SIMD2(dx, dy)) }
            } }
            return top
        }
        let sizes: [Float] = (-12...12).map { start * (1 + Float($0) * 0.01) }
        let tries = Parallel.map(sizes.count) { best(SIMD2(repeating: sizes[$0]), around: .zero, w / 10) }
        let first = tries.indices.max { tries[$0].score < tries[$1].score }!
        // Some cameras stretch their live picture a little, so width and height are looked at on their own.
        let around: [SIMD2<Float>] = (0..<169).map { k in
            let x = Float(k % 13 - 6) * 0.01, y = Float(k / 13 - 6) * 0.01
            return SIMD2(sizes[first] + x * start, sizes[first] + y * start)
        }
        let from = tries[first].shift, again = Parallel.map(around.count) { best(around[$0], around: from, 5) }
        let k = again.indices.max { again[$0].score < again[$1].score }!, size = around[k], block = SIMD2(Float(again[k].shift.x), Float(again[k].shift.y)) * 4
        let shift: SIMD2<Float> = aim + block - middle * size
        var m: [Float] = [size.x, 0, shift.x, 0, size.y, shift.y]
        // Then exactly: every line pulls its counterpart closer.
        var met: Float = 0
        for reach in [6, 5, 4, 3, 2, 2, 2] {
            var a = [Float](repeating: 0, count: 36), v = [Float](repeating: 0, count: 6)
            met = 0
            for p in points {
                let q = SIMD2(m[0] * p.at.x + m[1] * p.at.y + m[2], m[3] * p.at.x + m[4] * p.at.y + m[5])
                guard let d = Self.line(target, near: q, p.normal, reach: reach) else { continue }
                if abs(d) < 1.5 { met += 1 }
                let r = d / (Float(reach) + 1), weight = 1 - r * r, u = (p.at - middle) / 100, j = [p.normal.x * u.x, p.normal.x * u.y, p.normal.x, p.normal.y * u.x, p.normal.y * u.y, p.normal.y]
                for y in 0..<6 { v[y] += weight * j[y] * d; for x in 0..<6 { a[y * 6 + x] += weight * j[y] * j[x] } }
            }
            for i in 0..<6 { a[i * 6 + i] += 1 }
            guard let d = SearchScene.solve(a, v) else { return nil }
            m[0] += d[0] / 100; m[1] += d[1] / 100; m[2] += d[2] - (d[0] * middle.x + d[1] * middle.y) / 100
            m[3] += d[3] / 100; m[4] += d[4] / 100; m[5] += d[5] - (d[3] * middle.x + d[4] * middle.y) / 100
        }
        quality = met / Float(points.count)
        guard quality > 0.35, abs(m[0] / start - 1) < 0.2, abs(m[4] / start - 1) < 0.2 else { return nil }
        // Back to full size.
        matrix = simd_float3x3(rows: [SIMD3(m[0] * kb / ka, m[1] * kb / ka, m[2] * kb), SIMD3(m[3] * kb / ka, m[4] * kb / ka, m[5] * kb), SIMD3(0, 0, 1)])
    }

    /// Clear points on lines, spread over the whole picture.
    private static func points(_ e: EdgeMap, _ lines: [Float]) -> [(at: SIMD2<Float>, normal: SIMD2<Float>)] {
        let cell = 24, w = e.width, h = e.height
        var out: [(at: SIMD2<Float>, normal: SIMD2<Float>)] = []
        for cy in 0..<(h / cell) { for cx in 0..<(w / cell) {
            var found: [(Float, Int)] = []
            for y in max(4, cy * cell)..<min(h - 4, (cy + 1) * cell) { for x in max(4, cx * cell)..<min(w - 4, (cx + 1) * cell) where lines[y * w + x] > 0.5 { found.append((lines[y * w + x], y * w + x)) } }
            guard !found.isEmpty else { continue }
            for k in stride(from: 0, to: found.count, by: max(1, found.count / 4)) { let i = found[k].1; out.append((SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5), e.direction[i])) }
        } }
        return out
    }

    /// Distance to the clearest line of about the same direction along the normal.
    private static func line(_ target: (EdgeMap, [Float]), near p: SIMD2<Float>, _ n: SIMD2<Float>, reach: Int) -> Float? {
        let (e, lines) = target
        var best: Float = 0, distance: Float = 0
        for k in -reach...reach {
            let q = p + n * Float(k), x = Int(q.x), y = Int(q.y)
            guard q.x >= 0, q.y >= 0, x < e.width, y < e.height else { continue }
            let i = y * e.width + x, v = lines[i]
            guard v > 0.2, abs(simd_dot(e.direction[i], n)) > 0.9 else { continue }
            let near = Float(k) / Float(reach + 1), s = v * (1 - near * near)
            // The crest is somewhere in this pixel.
            if s > best { best = s; distance = simd_dot(SIMD2(Float(x) + 0.5, Float(y) + 0.5) - p, n) }
        }
        return best > 0 ? distance : nil
    }
}

extension Photo {
    /// The photo as the live camera would have seen it, pixel for pixel. What lies outside of the photo stays black.
    public func warped(by a: PhotoMapping, width: Int, height: Int) -> Photo {
        let back = a.matrix.inverse, w = self.width, h = self.height
        var out = [SIMD4<UInt8>](repeating: SIMD4(0, 0, 0, 255), count: width * height)
        pixels.withUnsafeBufferPointer { source in
            nonisolated(unsafe) let source = source
            Parallel.rows(height, &out, width) { y, row in
                for x in 0..<width {
                    let q = back * SIMD3(Float(x) + 0.5, Float(y) + 0.5, 1), px = q.x - 0.5, py = q.y - 0.5
                    guard px >= 0, py >= 0, px < Float(w - 1), py < Float(h - 1) else { continue }
                    let i = Int(px), j = Int(py), fx = px - Float(i), fy = py - Float(j), k = j * w + i
                    let top = SIMD4<Float>(source[k]) * (1 - fx) + SIMD4<Float>(source[k + 1]) * fx, bottom = SIMD4<Float>(source[k + w]) * (1 - fx) + SIMD4<Float>(source[k + w + 1]) * fx
                    row[x] = SIMD4<UInt8>(top * (1 - fy) + bottom * fy + 0.5)
                }
            }
        }
        return Photo(width: width, height: height, pixels: out)
    }
}
