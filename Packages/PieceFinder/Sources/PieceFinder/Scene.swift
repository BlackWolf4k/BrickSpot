import Foundation
import simd

/// A photo of loose bricks on a plain table, freed from uneven light: the table is 1 everywhere, black is 0.
public struct TableScene: Sendable {
    public let width: Int, height: Int
    /// Colour relative to the table around it, per pixel.
    let colors: [SIMD3<Float>]
    /// Brightness on a scale where equal steps look equal, from dark to light.
    let tone: Plane
    /// How much light the table gets in each cell, compared with its lighter parts.
    private let light: [Float]
    /// Size of a cell in pixels.
    private let cell: Int

    public init(_ p: Photo, cell: Int = 24) {
        let w = p.width, h = p.height, cw = (w + cell - 1) / cell, ch = (h + cell - 1) / cell
        width = w; height = h
        self.cell = cell
        // The table is what the brightest and least colourful part of the picture shows; see `spread` for how it is followed into shadows.
        let cells: [(color: SIMD3<Float>, level: Float)] = Parallel.map(cw * ch) { k in
            let x0 = k % cw * cell, y0 = k / cw * cell
            var found: [(Float, SIMD3<Float>)] = []
            for y in stride(from: y0, to: min(h, y0 + cell), by: 2) { for x in stride(from: x0, to: min(w, x0 + cell), by: 2) {
                let q = p.pixels[y * w + x], c = SIMD3(Float(q.x), Float(q.y), Float(q.z)) / 255
                found.append((c.x * 0.3 + c.y * 0.59 + c.z * 0.11, c))
            } }
            found.sort { $0.0 < $1.0 }
            // Neither the glare nor the bricks: a little below the brightest.
            let part = found[(found.count * 80 / 100)..<(found.count * 95 / 100)]
            let mean = part.reduce(SIMD3<Float>.zero) { $0 + $1.1 } / Float(max(1, part.count))
            return (mean, mean.x * 0.3 + mean.y * 0.59 + mean.z * 0.11)
        }
        let table = Self.spread(cells, cw, ch)
        var out = [SIMD3<Float>](repeating: .zero, count: w * h), tones = [Float](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { out in tones.withUnsafeMutableBufferPointer { tones in
            nonisolated(unsafe) let out = out, tones = tones
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let gy = min(Float(ch) - 1.001, max(0, (Float(y) + 0.5) / Float(cell) - 0.5)), j = Int(gy), fy = gy - Float(j)
                for x in 0..<w {
                    let gx = min(Float(cw) - 1.001, max(0, (Float(x) + 0.5) / Float(cell) - 0.5)), i = Int(gx), fx = gx - Float(i), k = j * cw + i
                    let white = (table[k] * (1 - fx) + table[k + 1] * fx) * (1 - fy) + (table[k + cw] * (1 - fx) + table[k + cw + 1] * fx) * fy
                    let q = p.pixels[y * w + x], c = SIMD3(Float(q.x), Float(q.y), Float(q.z)) / 255 / simd_max(white, SIMD3(repeating: 0.02))
                    out[y * w + x] = c
                    tones[y * w + x] = Self.tone(c.x * 0.3 + c.y * 0.59 + c.z * 0.11)
                }
            }
        } }
        colors = out
        tone = Plane(width: w, height: h, values: tones)
        let levels = table.map { $0.x * 0.3 + $0.y * 0.59 + $0.z * 0.11 }, most = max(0.01, levels.sorted()[levels.count * 90 / 100])
        light = levels.map { $0 / most }
    }

    /// How much light the table gets around a pixel: about 1 almost everywhere, less in a shadow.
    func light(at p: SIMD2<Float>) -> Float {
        let cw = (width + cell - 1) / cell, x = max(0, min(width - 1, Int(p.x))) / cell, y = max(0, min(height - 1, Int(p.y))) / cell
        return light[y * cw + x]
    }

    /// Dark plastic shows its edges by small differences, which count as much as large ones on light plastic.
    static func tone(_ v: Float) -> Float { log2(max(0, v) + 0.08) }

    /// Follows the table from its clearest places into shadows and behind bricks.
    private static func spread(_ cells: [(color: SIMD3<Float>, level: Float)], _ w: Int, _ h: Int) -> [SIMD3<Float>] {
        let levels = cells.map(\.level).sorted(), bright = levels[levels.count * 90 / 100]
        // The colour of the light, from the clearest cells.
        let clear = cells.filter { $0.level > 0.85 * bright }, tint = clear.reduce(SIMD3<Float>.zero) { $0 + $1.color / max(0.01, $1.level) } / Float(max(1, clear.count))
        func off(_ c: (color: SIMD3<Float>, level: Float), _ t: SIMD3<Float>) -> Float { simd_reduce_max(simd_abs(c.color / max(0.01, c.level) - t)) }
        var known = [SIMD3<Float>?](repeating: nil, count: cells.count), queue: [Int] = []
        for (i, c) in cells.enumerated() where c.level > 0.85 * bright && off(c, tint) < 0.12 { known[i] = c.color; queue.append(i) }
        var head = 0
        while head < queue.count {
            let i = queue[head], x = i % w, y = i / w, own = known[i]!, level = cells[i].level
            head += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where x + dx >= 0 && y + dy >= 0 && x + dx < w && y + dy < h {
                let j = i + dy * w + dx
                guard known[j] == nil, cells[j].level > 0.86 * level, cells[j].level < 1.2 * level, off(cells[j], own / max(0.01, level)) < 0.07 else { continue }
                known[j] = cells[j].color
                queue.append(j)
            }
        }
        // Fill the rest from the known cells around: coarser and coarser averages, then back to the fine grid.
        func fill(_ v: [SIMD4<Float>], _ w: Int, _ h: Int) -> [SIMD4<Float>] {
            guard w > 1 || h > 1, v.contains(where: { $0.w < 1 }) else { return v }
            let cw = (w + 1) / 2, ch = (h + 1) / 2
            var small = [SIMD4<Float>](repeating: .zero, count: cw * ch)
            for y in 0..<h { for x in 0..<w { small[y / 2 * cw + x / 2] += v[y * w + x] } }
            for i in small.indices where small[i].w > 1 { small[i] /= small[i].w }
            small = fill(small, cw, ch)
            var out = v
            for y in 0..<h { for x in 0..<w where v[y * w + x].w < 1 {
                // Smoothly between the coarse cells.
                let gx = min(Float(cw) - 1, max(0, (Float(x) + 0.5) / 2 - 0.5)), gy = min(Float(ch) - 1, max(0, (Float(y) + 0.5) / 2 - 0.5)), i = min(cw - 1, Int(gx)), j = min(ch - 1, Int(gy))
                let i1 = min(cw - 1, i + 1), j1 = min(ch - 1, j + 1), fx = gx - Float(i), fy = gy - Float(j)
                let s = (small[j * cw + i] * (1 - fx) + small[j * cw + i1] * fx) * (1 - fy) + (small[j1 * cw + i] * (1 - fx) + small[j1 * cw + i1] * fx) * fy
                out[y * w + x] = v[y * w + x] + s * (1 - v[y * w + x].w)
            } }
            return out
        }
        let filled = fill(known.map { $0.map { SIMD4($0, 1) } ?? .zero }, w, h)
        return filled.map { $0.w > 0 ? SIMD3($0.x, $0.y, $0.z) / $0.w : SIMD3(repeating: max(0.05, bright)) }
    }
}
