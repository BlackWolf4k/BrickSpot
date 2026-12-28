import BrickParts
import Foundation
import simd

/// Lays the shape of a part over a piece that was recognised without it, going by where the piece lies.
struct LateFitter {
    let analysis: DrawingAnalysis
    let sights: SightStore
    /// Piece of every face, -1 for none.
    let owner: [Int]
    let zoom: Float

    /// How well a shape lies on the areas of its piece.
    struct Match { var fit: FitPlate.Fit, inside: Float, paper: Float, lines: Float, value: Float }

    func pose(of p: Int, entry: Int) -> SceneSolver.Pose? {
        guard let mesh = sights.meshes[entry] else { return nil }
        let faces = analysis.faces, mine = owner.indices.filter { owner[$0] == p }
        guard let first = mine.first else { return nil }
        let area = mine.reduce(0) { $0 + faces.faces[$1].area }, box = mine.dropFirst().reduce(faces.faces[first].bounds) { $0.union(faces.faces[$1].bounds) }
        guard area >= 60 else { return nil }
        let all = sights.sights(of: entry, mirrored: analysis.groups.camera.mirrored), plate = analysis.plate, camera = plate.camera
        // Only sides that are large enough to hold all of the piece.
        let large = all.indices.filter { n in
            let h = all[n].half, w = camera.axes, reach = SIMD2(abs(w[0].x) * h.x + abs(w[1].x) * h.y + abs(w[2].x) * h.z, abs(w[0].y) * h.x + abs(w[1].y) * h.y + abs(w[2].y) * h.z) * 2 * zoom * 1.1
            return reach.x + 5 > Float(box.width) && reach.y + 5 > Float(box.height)
        }
        let spots = plate.search(large.map { all[$0] }, in: PixelRect(x: box.x - 6, y: box.y - 6, width: box.width + 12, height: box.height + 12), zooms: zoom * 0.93...zoom * 1.08, least: 0.3, limit: 160, apart: 3)
        /// Lies as close as possible to the lines next to the piece; lines of whatever hides it do not count.
        func settled(_ n: Int, _ at: SIMD2<Float>, _ z: Float) -> Match? {
            let f = plate.refined(.init(sight: n, at: at, zoom: z, score: 0), all[n], usual: zoom, slack: 0.03) { q, side in shows(p, q + side * 2.6) || shows(p, q - side * 2.6) }
            return match(f, all[n], mesh, p, area: Float(area), camera)
        }
        var found: [Match] = []
        for s in spots {
            let n = large[s.sight], f = plate.refined(.init(sight: n, at: s.at, zoom: s.zoom, score: 0), all[n], usual: zoom, slack: 0.03)
            guard f.share > 0.25 else { continue }
            if let m = match(f, all[n], mesh, p, area: Float(area), camera) { found.append(m); if let m = settled(n, f.at, f.zoom) { found.append(m) } }
        }
        found.sort { $0.value > $1.value }
        // Lines often run in parallel a few pixels apart, so the right ones may be next to those that were found.
        for m in found.prefix(3) { for k in 0..<8 {
            let t = Float(k) * .pi / 4
            if let other = settled(m.fit.sight, m.fit.at + SIMD2(cos(t), sin(t)) * 4.5, m.fit.zoom) { found.append(other) }
        } }
        let best = found.max { $0.value < $1.value }
        guard let best else { return nil }
        let sight = all[best.fit.sight], (view, _) = PartView.laid(mesh, sight, best.fit, camera: camera)
        return SceneSolver.Pose(entry: entry, fit: best.fit, stencil: Stencil(view, isUpright: sight.turn.isUpright, showsUnderside: sight.showsUnderside, isExact: true, tolerance: 2))
    }

    private func shows(_ p: Int, _ q: SIMD2<Float>) -> Bool {
        let faces = analysis.faces, x = Int(q.x), y = Int(q.y)
        guard x >= 0, y >= 0, x < faces.width, y < faces.height else { return false }
        let f = Int(faces.labels[y * faces.width + x])
        return f > 0 && owner[f - 1] == p
    }

    /// Nothing if the shape does not cover the piece, or covers paper.
    func match(_ f: FitPlate.Fit, _ sight: PartSight, _ mesh: Mesh, _ p: Int, area: Float, _ camera: DrawingCamera) -> Match? {
        let faces = analysis.faces, w = faces.width, h = faces.height, near = analysis.graph.nearest, body = PiecePainter.Body(mesh, sight, f, camera: camera)
        var inside: Float = 0, paper: Float = 0, all: Float = 0, open: Float = 0, tones: [(ratio: Float, weight: Float)] = []
        // Each kind of side has a shade of its own.
        let mirrored = analysis.groups.camera.mirrored
        var factor = [Float](repeating: 0, count: 8)
        factor[Int(PartView.Kind.top)] = 1; factor[Int(PartView.Kind.cap)] = 1; factor[Int(PartView.Kind.left)] = mirrored ? 0.956 : 0.925; factor[Int(PartView.Kind.right)] = mirrored ? 1.018 : 1.035
        for j in 0..<body.height { for i in 0..<body.width {
            let s = body.share[j * body.width + i], x = i + body.x, y = j + body.y
            guard s > 0 else { continue }
            all += s
            guard x >= 0, y >= 0, x < w, y < h else { paper += s; continue }
            let k = y * w + x, f = Int(faces.labels[k]) - 1
            if f >= 0, owner[f] == p {
                inside += s
                let t = factor[Int(body.kinds[j * body.width + i])]
                if t > 0 { tones.append((Float(faces.faces[f].color.luma) / t, s)) }
            } else if near[k] == 0, !analysis.map.overlay[k] { paper += s } else if f >= 0, owner[f] < 0 { open += s }
        } }
        let covered = inside / area, blank = paper / max(1, all)
        guard covered > 0.86, blank < 0.05, inside > 0.12 * all else { return nil }
        // Its lines next to the piece.
        var seen = 0, hits = 0
        for x in sight.samples {
            let q = camera.place(x.at, from: f.at, zoom: f.zoom), v = simd_normalize(camera.direction(x.along, at: q)), side = SIMD2(-v.y, v.x) * 2.6
            guard shows(p, q + side) || shows(p, q - side) else { continue }
            seen += 1
            if analysis.plate.lines.offset(from: q, along: v, reach: 1.8) != nil { hits += 1 }
        }
        let lines = Float(hits) / Float(max(1, seen))
        guard lines > 0.55 else { return nil }
        // How far the shades are from what they should be, on average.
        var shade: Float = 0
        if !tones.isEmpty {
            tones.sort { $0.ratio < $1.ratio }
            let light = tones[tones.count / 2].ratio
            shade = tones.reduce(0) { $0 + min(0.15, abs($1.ratio / light - 1)) * $1.weight } / max(1, tones.reduce(0) { $0 + $1.weight })
        }
        return Match(fit: f, inside: covered, paper: blank, lines: lines, value: 2 * covered + 1.5 * lines - 4 * blank - 0.6 * open / max(1, all) - 0.35 * (1 - inside / max(1, all)) - 10 * shade)
    }
}
