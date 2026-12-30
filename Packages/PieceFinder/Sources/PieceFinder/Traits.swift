import Foundation
import simd

/// What the photo shows where a piece is supposed to be, counted in millimetres of line and square millimetres of surface.
/// How much each count speaks for or against the piece was learned from photos of known pieces.
struct Traits: Sendable {
    /// Outline next to the table, to plastic of the same colour, to something else; then the lines inside: faint ones, strong ones, studs and
    /// dents; five steps of clarity each. Then lines that do not belong there, and the colour of level and of other faces. Then the plain table
    /// where there should be a piece: surface, and outline with nothing but table on both sides. Finally how much of its least visible side is
    /// missing, from 0 to 1: because the same surface goes on, and because the table does. For clear pieces also the lines that shine through, in
    /// the same steps of clarity.
    static let count = 7 * 5 + 3 + 12 + 2 + 2 + 5, faces = 38..<50
    var values = [Float](repeating: 0, count: count)

    static func liveliness(_ v: Float) -> Int { v < 0.06 ? 0 : v < 0.12 ? 1 : v < 0.2 ? 2 : v < 0.4 ? 3 : 4 }
    static func step(_ clarity: Float) -> Int { clarity < 0.05 ? 0 : clarity < 0.3 ? 1 : clarity < 0.6 ? 2 : clarity < 0.9 ? 3 : 4 }
}

extension SearchScene {
    /// An `other` picture of the same table from the same place may show an edge where this one does not. Then the surface does not go on there.
    func traits(_ v: PieceView, _ shape: Shape, _ placement: Placement, _ evidence: Evidence, table ground: Evidence, besides other: SearchScene? = nil) -> Traits {
        var t = Traits()
        let millimetre = 1 / overhead.scale, w = v.width, h = v.height
        // Pieces that may look like the table themselves are not judged by it.
        let isUnlikeTable = evidence.ofTable < -1.5
        func isBare(_ q: SIMD2<Float>) -> Bool { q.x >= 0 && q.y >= 0 && Int(q.x) < width && Int(q.y) < height && bare[Int(q.y) * width + Int(q.x)] }
        // By the direction a side faces: its length, and how much of it is missing for either reason.
        var sides = [SIMD3<Float>](repeating: .zero, count: 24)
        for p in v.outline {
            let q = p.at + center, c = line(near: q, p.normal, reach: 2).clarity, o = q + p.normal * 4, x = Int(o.x), y = Int(o.y)
            var side = 2
            if o.x >= 0, o.y >= 0, x < width, y < height {
                let e = evidence[y * width + x]
                if ground[y * width + x] > max(0, e) { side = 0 } else if e > 0 { side = 1 }
            }
            let length = millimetre * p.length, i = q - p.normal * 4, isEmpty = isUnlikeTable && isBare(o) && isBare(i)
            t.values[side * 5 + Traits.step(c)] += length
            if isEmpty { t.values[51] += length }
            let goesOn = side == 1 && c < 0.3 && (other?.line(near: q, p.normal, reach: 2).clarity ?? 0) < 0.3 && i.x >= 0 && i.y >= 0 && Int(i.x) < width && Int(i.y) < height && evidence[Int(i.y) * width + Int(i.x)] > 0
            sides[Int((atan2(p.normal.y, p.normal.x) / (2 * .pi) + 1) * 24) % 24] += SIMD3(length, goesOn ? length : 0, isEmpty ? length : 0)
        }
        for k in 0..<24 {
            let s = sides[k] + sides[(k + 1) % 24] + sides[(k + 23) % 24]
            if s.x > 6 { t.values[52] = max(t.values[52], s.y / s.x); t.values[53] = max(t.values[53], s.z / s.x) }
        }
        for p in v.inner where p.strength > 0.3 {
            let c = line(near: p.at + center, p.normal, reach: 2).clarity
            if p.kind != .dent { t.values[(p.kind == .stud ? 25 : p.strength > 0.7 ? 20 : 15) + Traits.step(c)] += millimetre * p.length }
        }
        // They are blurred, and the plastic never bends the light exactly as expected.
        for p in v.through where p.kind != .dent { t.values[54 + Traits.step(line(near: p.at + center, p.normal, reach: 3).clarity)] += millimetre * p.length }
        let turn = simd_float3x3(placement.turn), area = millimetre * millimetre
        // A tile has at least some spots that are perfectly even where a plate has its dents.
        let uneven = unevenness(v, shape, placement).sorted()
        if !uneven.isEmpty { t.values[30 + Traits.liveliness(uneven[uneven.count / 4])] += 16 * Float(uneven.count) }
        for y in 4..<(h - 4) { for x in 4..<(w - 4) {
            let k = y * w + x, triangle = v.triangles[k]
            guard triangle >= 0 else { continue }
            let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) + v.corner + center, i = Int(q.y) * width + Int(q.x)
            guard q.x >= 0, q.y >= 0, Int(q.x) < width, Int(q.y) < height else { continue }
            let e = evidence[i], isLevel = abs((turn * shape.normals[Int(triangle)]).z) > 0.8
            t.values[38 + (isLevel ? 0 : 6) + (e < -2 ? 0 : e < -1 ? 1 : e < 0 ? 2 : e < 0.5 ? 3 : e < 1 ? 4 : 5)] += area
            // A little inside, since pieces are never fitted perfectly.
            if isUnlikeTable, bare[i], v.triangles[k - 3] >= 0, v.triangles[k + 3] >= 0, v.triangles[k - 3 * w] >= 0, v.triangles[k + 3 * w] >= 0 { t.values[50] += area }
            guard strays[i] > 0.25 else { continue }
            var isKnown = false
            search: for b in -3...3 { for a in -3...3 where v.marks[(y + b) * w + x + a] != 0 { isKnown = true; break search } }
            if !isKnown { t.values[35 + (strays[i] < 0.5 ? 0 : strays[i] < 0.8 ? 1 : 2)] += millimetre * v.weight(ofStray: k) }
        } }
        return t
    }

    /// Dents are too small to show as lines, but light and shade in them make the surface uneven: how much, for each dent in view.
    func unevenness(_ v: PieceView, _ shape: Shape, _ placement: Placement) -> [Float] {
        let turn = simd_float3x3(placement.turn), reach = 6
        return shape.dents.compactMap { d in
            guard (turn * d.up).z > 0.8 else { return nil }
            let q = overhead(turn * d.at + placement.at) + center
            var sum: Float = 0, squares: Float = 0, n: Float = 0
            for b in -reach...reach { for a in -reach...reach where a * a + b * b <= reach * reach {
                let i = Int(q.x) + a, j = Int(q.y) + b
                guard i >= 0, j >= 0, i < width, j < height else { continue }
                let tone = Float(table.colors[j * width + i].w)
                sum += tone; squares += tone * tone; n += 1
            } }
            return n > 60 ? sqrt(max(0, squares / n - sum * sum / (n * n))) : nil
        }
    }
}
