import Foundation
import simd

/// A photo of loose bricks on a plain table, freed from uneven light: the table is 1 everywhere, black is 0.
public struct TableScene: Sendable {
    public let width: Int, height: Int
    /// Colour relative to the table around it, and in the last place its brightness as in `tone`, per pixel.
    let colors: Field<SIMD4<Float16>>
    /// What kind of colour each pixel has, as in `Plastic.index`.
    let kinds: Field<UInt16>
    /// How much light the table gets in each cell, compared with its lighter parts.
    private let light: [Float]
    /// Size of a cell in pixels.
    private let cell: Int

    /// As in `Programs`.
    private struct Cells { let width: UInt32, height: UInt32, columns: UInt32, rows: UInt32, size: UInt32 }

    /// `cell` can be 24 pixels at most.
    public init(_ p: Photo, cell: Int = 24) { self.init(Field(p.pixels), width: p.width, height: p.height, cell: cell) }

    /// `steps` make the picture.
    init(_ pixels: Field<SIMD4<UInt8>>, width w: Int, height h: Int, cell: Int = 24, after steps: [Graphics.Step] = []) {
        let cw = (w + cell - 1) / cell, ch = (h + cell - 1) / cell, cells = Cells(width: UInt32(w), height: UInt32(h), columns: UInt32(cw), rows: UInt32(ch), size: UInt32(cell))
        width = w; height = h
        self.cell = cell
        // The table is what the brightest and least colourful part of the picture shows; see `spread` for how it is followed into shadows.
        let found = Field<SIMD4<Float>>(cw * ch)
        Graphics.shared.run(steps + [.init("cells", [pixels, found], cells, over: (cw, ch))])
        let table = Self.spread((0..<(cw * ch)).map { let c = SIMD3(found[$0].x, found[$0].y, found[$0].z); return (c, c.x * 0.3 + c.y * 0.59 + c.z * 0.11) }, cw, ch)
        colors = Field(w * h); kinds = Field(w * h)
        Graphics.shared.run([.init("even", [pixels, Field(table.map { SIMD4($0, 0) }), colors, kinds], cells, SIMD2(Plastic.low, Float(Plastic.bins) / (Plastic.high - Plastic.low)), over: (w, h))])
        let levels = table.map { $0.x * 0.3 + $0.y * 0.59 + $0.z * 0.11 }, most = max(0.01, levels.sorted()[levels.count * 90 / 100])
        light = levels.map { $0 / most }
    }

    /// Red, green and blue of a pixel relative to the table around it.
    @inline(__always) func color(_ i: Int) -> SIMD3<Float> { let c = SIMD4<Float>(colors[i]); return SIMD3(c.x, c.y, c.z) }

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
