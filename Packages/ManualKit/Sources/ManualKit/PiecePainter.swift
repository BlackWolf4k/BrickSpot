import BrickParts
import Foundation
import simd

/// Gives every piece of a finished drawing its area and its outline: the exact shape where it is known, less whatever hides it, and
/// the colour areas otherwise.
struct PiecePainter {
    let analysis: DrawingAnalysis
    let sights: SightStore
    /// Piece of every face, -1 for none.
    private(set) var owner: [Int]
    let poses: [SceneSolver.Pose?]
    /// Whether the plastic of a piece could look like a face.
    let fits: (_ face: Int, _ piece: Int) -> Bool
    /// Whether a face is as young as a piece, rather than something that was there before.
    let isYoung: (_ face: Int, _ piece: Int) -> Bool

    struct Result {
        /// Piece of every pixel, -1 for none.
        var pieceOfPixel: [Int16]
        /// What can be seen of each piece, as closed lines in pixels.
        var outlines: [[[SIMD2<Float>]]]
        /// Whether the outline is that of the part's true shape.
        var isExact: [Bool]
    }

    /// An exact shape where it lies in the drawing.
    struct Body {
        var x: Int, y: Int, width: Int, height: Int
        /// How much of every pixel it covers, and which kind of side it shows there.
        var share: [Float], kinds: [UInt8]

        @inline(__always) func index(_ px: Int, _ py: Int) -> Int? {
            let i = px - x, j = py - y
            return i >= 0 && j >= 0 && i < width && j < height ? j * width + i : nil
        }
        @inline(__always) subscript(_ px: Int, _ py: Int) -> Float { index(px, py).map { share[$0] } ?? 0 }

        init(_ mesh: Mesh, _ sight: PartSight, _ f: FitPlate.Fit, camera: DrawingCamera) {
            let k = 3, m = sight.turn.matrix, d = camera.toViewer
            var low = SIMD2<Float>(repeating: .infinity), high = -low
            var points = mesh.corners.map { p -> SIMD3<Float> in
                let u = m * (p - sight.middle), q = camera.place(u, from: f.at, zoom: f.zoom)
                low = simd_min(low, q); high = simd_max(high, q)
                return SIMD3(q.x, q.y, simd_dot(u, d))
            }
            x = Int(low.x.rounded(.down)) - 1; y = Int(low.y.rounded(.down)) - 1
            width = Int(high.x.rounded(.up)) - x + 2; height = Int(high.y.rounded(.up)) - y + 2
            for i in points.indices { points[i] = SIMD3((points[i].x - Float(x)) * Float(k), (points[i].y - Float(y)) * Float(k), points[i].z) }
            let w = width
            var raster = Raster(width: w * k, height: height * k)
            raster.draw(points)
            share = [Float](repeating: 0, count: w * height)
            kinds = [UInt8](repeating: 0, count: w * height)
            for (i, t) in raster.triangle.enumerated() where t >= 0 {
                let row = i / (w * k), column = i % (w * k), j = row / k * w + column / k
                share[j] += 1 / Float(k * k)
                if row % k == 1, column % k == 1 { kinds[j] = sight.kinds[Int(t)] }
            }
        }
    }

    /// What a pixel inside a body says about it.
    private enum Sign { static let outside: UInt8 = 0, seen: UInt8 = 1, hidden: UInt8 = 2, open: UInt8 = 3 }

    init(analysis: DrawingAnalysis, sights: SightStore, owner: [Int], poses: [SceneSolver.Pose?], fits: @escaping (_ face: Int, _ piece: Int) -> Bool, isYoung: @escaping (_ face: Int, _ piece: Int) -> Bool) {
        self.analysis = analysis; self.sights = sights; self.owner = owner; self.poses = poses; self.fits = fits; self.isYoung = isYoung
    }

    mutating func run() -> Result {
        let count = poses.count, w = analysis.faces.width, h = analysis.faces.height
        var bodies = [Body?](repeating: nil, count: count)
        let known = Parallel.map(count) { [poses, sights, camera = analysis.plate.camera, mirrored = analysis.groups.camera.mirrored] p -> Body? in
            guard let pose = poses[p], let mesh = sights.meshes[pose.entry] else { return nil }
            return Body(mesh, sights.sights(of: pose.entry, mirrored: mirrored)[pose.fit.sight], pose.fit, camera: camera)
        }
        for p in 0..<count { bodies[p] = known[p].flatMap { holds($0, p) ? $0 : nil } }
        // Where one exact shape stands in front of another, the drawing tells which.
        var cuts = bodies.map { $0.map { [Float](repeating: 0, count: $0.width * $0.height) } ?? [] }
        let shades = bodies.indices.map { p in bodies[p].map { self.shades(of: $0, p) } ?? [] }
        for p in 0..<count { for q in (p + 1)..<max(p + 1, count) { if let a = bodies[p], let b = bodies[q] { cross(a, p, shades[p], b, q, shades[q], &cuts) } } }

        var out = Result(pieceOfPixel: [Int16](repeating: -1, count: w * h), outlines: [[[SIMD2<Float>]]](repeating: [], count: count), isExact: bodies.map { $0 != nil })
        var top = [Float](repeating: 0.5, count: w * h)
        for p in 0..<count {
            guard let b = bodies[p] else { continue }
            let field = visible(b, p, cut: cuts[p], shades[p], bodies)
            out.outlines[p] = Contour.trace(width: b.width, height: b.height) { field[$1 * b.width + $0] }.map { $0.map { $0 + SIMD2(Float(b.x), Float(b.y)) } }
            for j in 0..<b.height { for i in 0..<b.width {
                let x = i + b.x, y = j + b.y, v = field[j * b.width + i]
                guard x >= 0, y >= 0, x < w, y < h, v > top[y * w + x] else { continue }
                top[y * w + x] = v; out.pieceOfPixel[y * w + x] = Int16(p)
            } }
        }
        paintRest(&out, bodies)
        return out
    }

    /// A shape that lies elsewhere than the areas of its piece says nothing.
    private func holds(_ b: Body, _ p: Int) -> Bool {
        let w = analysis.faces.width, near = analysis.graph.nearest
        var inside = 0, all = 0
        for (i, f) in near.enumerated() where f > 0 && owner[Int(f) - 1] == p {
            let x = i % w, y = i / w
            all += 1
            if max(b[x, y], b[x - 1, y], b[x + 1, y], b[x, y - 1], b[x, y + 1]) > 0.5 { inside += 1 }
        }
        return inside * 10 >= 6 * all
    }

    // MARK: Exact shapes

    /// The brightness in which a piece shows each kind of side, 0 where nothing tells.
    private func shades(of b: Body, _ p: Int) -> [Float] {
        let map = analysis.faces
        var kinds = [Int: [Int]]()
        for j in 0..<b.height { for i in 0..<b.width where b.share[j * b.width + i] > 0.5 {
            let x = i + b.x, y = j + b.y
            guard x >= 0, y >= 0, x < map.width, y < map.height else { continue }
            let f = Int(map.labels[y * map.width + x]) - 1
            if f >= 0, owner[f] == p, map.faces[f].color.luma >= InkMap.inkLuma { kinds[f, default: [Int](repeating: 0, count: 8)][Int(b.kinds[j * b.width + i])] += 1 }
        } }
        var sum = [SIMD2<Float>](repeating: .zero, count: 8)
        for (f, n) in kinds {
            guard let main = n.indices.max(by: { n[$0] < n[$1] }), n[main] * 10 > map.faces[f].area * 7 else { continue }
            sum[main] += SIMD2(Float(map.faces[f].color.luma), 1) * Float(n[main])
        }
        return sum.map { $0.y > 0 ? $0.x / $0.y : 0 }
    }

    /// Settles which of two shapes is in front wherever they overlap, and cuts it out of the other one.
    private mutating func cross(_ a: Body, _ p: Int, _ shadesA: [Float], _ b: Body, _ q: Int, _ shadesB: [Float], _ cuts: inout [[Float]]) {
        let map = analysis.faces
        let x0 = max(a.x, b.x, 0), y0 = max(a.y, b.y, 0), x1 = min(a.x + a.width, b.x + b.width, map.width), y1 = min(a.y + a.height, b.y + b.height, map.height), w = x1 - x0, h = y1 - y0
        guard w > 2, h > 2 else { return }
        var both = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { both[y * w + x] = a[x + x0, y + y0] > 0.5 && b[x + x0, y + y0] > 0.5 } }
        // Neighbours that merely touch overlap by less than three pixels.
        both = Self.opened(both, w, h)
        for part in Self.parts(both, w, h) {
            var votes = 0, off = SIMD3<Float>.zero, inside: [Int: Int] = [:]
            for i in part {
                let x = i % w + x0, y = i / w + y0, f = Int(map.labels[y * map.width + x]) - 1
                guard f >= 0 else { continue }
                votes += owner[f] == p ? 1 : owner[f] == q ? -1 : 0
                inside[f, default: 0] += 1
                let one = shadesA[Int(a.kinds[a.index(x, y)!])], two = shadesB[Int(b.kinds[b.index(x, y)!])], luma = Float(map.faces[f].color.luma)
                if one > 0, two > 0, luma >= Float(InkMap.inkLuma) { off += SIMD3(abs(luma - one), abs(luma - two), 1) }
            }
            // The shade of what is drawn there says it best; without a hint, the smaller one is more likely to sit on the larger one.
            var isFirst = votes != 0 ? votes > 0 : a.share.reduce(0, +) < b.share.reduce(0, +)
            if off.z * 4 > Float(part.count), abs(off.x - off.y) > 2 * off.z { isFirst = off.x < off.y }
            for (f, n) in inside where n * 2 > map.faces[f].area && (owner[f] == p || owner[f] == q) { owner[f] = isFirst ? p : q }
            let front = isFirst ? a : b, back = isFirst ? b : a, loser = isFirst ? q : p
            for i in part { for dy in -1...1 { for dx in -1...1 {
                let x = i % w + x0 + dx, y = i / w + y0 + dy
                if let k = back.index(x, y) { cuts[loser][k] = max(cuts[loser][k], front[x, y]) }
            } } }
        }
    }

    /// How much of every pixel of a body can be seen.
    private func visible(_ b: Body, _ p: Int, cut: [Float], _ shades: [Float], _ bodies: [Body?]) -> [Float] {
        let map = analysis.faces, w = map.width, h = map.height, bw = b.width, bh = b.height
        let isSeen = faces(of: b, p, shades, bodies)
        var sign = [UInt8](repeating: Sign.outside, count: bw * bh)
        for j in 0..<bh { for i in 0..<bw where b.share[j * bw + i] > 0.01 && cut[j * bw + i] < 0.5 {
            let x = i + b.x, y = j + b.y, k = j * bw + i
            sign[k] = Sign.open
            guard x >= 0, y >= 0, x < w, y < h, !analysis.map.overlay[y * w + x] else { continue }
            let f = Int(map.labels[y * w + x]) - 1
            if f >= 0, map.faces[f].color.luma >= InkMap.inkLuma { sign[k] = isSeen[f] == true ? Sign.seen : Sign.hidden } else if b.kinds[k] == PartView.Kind.stem { sign[k] = Sign.seen }
        } }
        // Lines and arrows go with whatever is closest.
        for wanted in [Sign.seen, Sign.hidden] where !sign.contains(wanted) && wanted == Sign.seen { return zip(b.share, cut).map { min($0, 1 - $1) } }
        var ring = sign.indices.filter { sign[$0] == Sign.seen || sign[$0] == Sign.hidden }
        while !ring.isEmpty {
            var next: [Int] = []
            for k in ring {
                let x = k % bw, y = k / bw
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where x + dx >= 0 && x + dx < bw && y + dy >= 0 && y + dy < bh {
                    let o = (y + dy) * bw + x + dx
                    if sign[o] == Sign.open { sign[o] = sign[k]; next.append(o) }
                }
            }
            ring = next
        }
        // Next to its outline a shape can be a pixel off, so only what is wider than that hides anything.
        var hidden = Self.opened(sign.map { $0 == Sign.hidden }, bw, bh)
        let rest = Self.parts(zip(b.share, zip(cut, hidden)).map { $0 > 0.5 && $1.0 < 0.5 && !$1.1 }, bw, bh), largest = rest.map(\.count).max() ?? 0
        for part in rest where part.count < max(10, largest / 30) { for i in part { hidden[i] = true } }
        let veil = Self.softened(hidden, bw, bh)
        return b.share.indices.map { min(b.share[$0], 1 - cut[$0], 1 - veil[$0]) }
    }

    /// For every face that a body reaches, whether it is a side of the body rather than something in front.
    private func faces(of b: Body, _ p: Int, _ shades: [Float], _ bodies: [Body?]) -> [Int: Bool] {
        let map = analysis.faces, w = map.width, h = map.height
        // The sides of the part, each in one piece as it should look.
        let sides = Self.parts(of: b.kinds, b.width, b.height)
        struct Overlap { var inside = 0, claimed = 0, sides: [Int32: Int] = [:], kinds = [Int](repeating: 0, count: 8) }
        var found: [Int: Overlap] = [:]
        for j in 0..<b.height { for i in 0..<b.width where b.share[j * b.width + i] > 0.5 {
            let x = i + b.x, y = j + b.y
            guard x >= 0, y >= 0, x < w, y < h else { continue }
            let f = Int(map.labels[y * w + x]) - 1
            guard f >= 0 else { continue }
            found[f, default: Overlap()].inside += 1
            found[f]!.sides[sides.number[j * b.width + i], default: 0] += 1
            found[f]!.kinds[Int(b.kinds[j * b.width + i])] += 1
            if owner[f] >= 0, owner[f] != p, bodies[owner[f]].map({ $0[x, y] > 0.5 }) ?? true { found[f]!.claimed += 1 }
        } }
        return found.reduce(into: [:]) { out, item in
            let (f, o) = item, face = map.faces[f]
            if owner[f] == p { out[f] = true; return }
            // It belongs to another piece, unless that one's exact shape lies elsewhere.
            if o.claimed * 2 > o.inside { out[f] = false; return }
            guard fits(f, p) else { out[f] = false; return }
            // A face with just the size and place of one of its sides is that side.
            let side = o.sides.max { ($0.value, $0.key) < ($1.value, $1.key) }!, size = side.key >= 0 ? sides.sizes[Int(side.key)] : .max / 4
            if Float(side.value) > 0.6 * Float(face.area + size - side.value) { out[f] = true; return }
            if isYoung(f, p) { out[f] = o.inside * 2 > face.area; return }
            // Something that was there before, unless it lies wholly inside and has just the shade that belongs there.
            guard owner[f] < 0, o.inside * 100 > face.area * 88, let main = o.kinds.indices.max(by: { o.kinds[$0] < o.kinds[$1] }), o.kinds[main] * 10 > o.inside * 7, shades[main] > 0 else { out[f] = false; return }
            out[f] = abs(Float(face.color.luma) - shades[main]) < max(2.5, 0.025 * shades[main])
        }
    }

    // MARK: Everything else

    /// Pieces without an exact shape are as large as their areas.
    private func paintRest(_ out: inout Result, _ bodies: [Body?]) {
        let w = analysis.faces.width, h = analysis.faces.height, near = analysis.graph.nearest, count = bodies.count
        var low = [SIMD2<Int>](repeating: SIMD2(w, h), count: count), high = [SIMD2<Int>](repeating: SIMD2(-1, -1), count: count)
        func piece(_ i: Int) -> Int? {
            guard near[i] > 0, out.pieceOfPixel[i] < 0 else { return nil }
            let p = owner[Int(near[i]) - 1]
            return p >= 0 && bodies[p] == nil ? p : nil
        }
        for y in 0..<h { for x in 0..<w { if let p = piece(y * w + x) { low[p] = SIMD2(min(low[p].x, x), min(low[p].y, y)); high[p] = SIMD2(max(high[p].x, x), max(high[p].y, y)) } } }
        for p in 0..<count where bodies[p] == nil && high[p].x >= 0 {
            // Room for closing notches.
            let o = low[p] &- 3, cw = high[p].x - o.x + 4, ch = high[p].y - o.y + 4
            var mine = [Bool](repeating: false, count: cw * ch)
            for y in low[p].y...high[p].y { for x in low[p].x...high[p].x where piece(y * w + x) == p { mine[(y - o.y) * cw + x - o.x] = true } }
            // Narrow notches where the dark sides of studs went to a neighbour, holes, and hairs.
            mine = Self.closed(mine, cw, ch, by: 2)
            let clean = Self.opened(mine, cw, ch)
            if clean.contains(true) { mine = clean }
            for part in Self.parts(mine.map { !$0 }, cw, ch) where part.count < 60 && !part.contains(where: { $0 % cw == 0 || $0 / cw == 0 || $0 % cw == cw - 1 || $0 / cw == ch - 1 }) { for i in part { mine[i] = true } }
            let all = Self.parts(mine, cw, ch), largest = all.map(\.count).max() ?? 0
            for part in all where part.count < max(12, largest / 25) && part.count < largest { for i in part { mine[i] = false } }
            for j in 0..<ch { for i in 0..<cw where mine[j * cw + i] {
                let x = i + o.x, y = j + o.y
                if x >= 0, y >= 0, x < w, y < h, near[y * w + x] > 0 || analysis.map.overlay[y * w + x], out.pieceOfPixel[y * w + x] < 0 { out.pieceOfPixel[y * w + x] = Int16(p) } else { mine[j * cw + i] = false }
            } }
            let soft = Self.softened(mine, cw, ch)
            out.outlines[p] = Contour.trace(width: cw, height: ch, tolerance: 0.7) { soft[$1 * cw + $0] }.map { $0.map { $0 + SIMD2(Float(o.x), Float(o.y)) } }
        }
    }

    // MARK: Masks

    /// Without everything that is less than three pixels wide.
    static func opened(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var core = [Bool](repeating: false, count: w * h), out = core
        // Beyond the edge it goes on as it is there.
        for y in 0..<h { for x in 0..<w where m[y * w + x] {
            var isCore = true
            for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where !m[yy * w + xx] { isCore = false } }
            core[y * w + x] = isCore
        } }
        for y in 0..<h { for x in 0..<w where core[y * w + x] {
            for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) { out[yy * w + xx] = true } }
        } }
        return out
    }

    /// With notches filled that are up to twice `radius` wide.
    static func closed(_ m: [Bool], _ w: Int, _ h: Int, by radius: Int) -> [Bool] {
        let grown = Distance.grown(m, w, h, by: radius), depth = Distance.toOutside(grown, w, h)
        return m.indices.map { m[$0] || grown[$0] && Int(depth[$0]) > radius }
    }

    /// The separate parts of a mask, as lists of pixels.
    static func parts(_ m: [Bool], _ w: Int, _ h: Int) -> [[Int]] {
        var left = m, out: [[Int]] = []
        for start in m.indices where left[start] {
            var part = [start], next = 0
            left[start] = false
            while next < part.count {
                let i = part[next], x = i % w, y = i / w
                next += 1
                if x > 0, left[i - 1] { left[i - 1] = false; part.append(i - 1) }
                if x < w - 1, left[i + 1] { left[i + 1] = false; part.append(i + 1) }
                if y > 0, left[i - w] { left[i - w] = false; part.append(i - w) }
                if y < h - 1, left[i + w] { left[i + w] = false; part.append(i + w) }
            }
            out.append(part)
        }
        return out
    }

    /// Areas of equal kind: the number of the area at every pixel, -1 for none, and the size of each.
    static func parts(of kinds: [UInt8], _ w: Int, _ h: Int) -> (number: [Int32], sizes: [Int]) {
        var number = [Int32](repeating: -1, count: w * h), sizes: [Int] = [], open: [Int] = []
        for start in kinds.indices where kinds[start] != 0 && number[start] < 0 {
            let k = kinds[start], n = Int32(sizes.count)
            var size = 0
            number[start] = n
            open.append(start)
            while let i = open.popLast() {
                let x = i % w, y = i / w
                size += 1
                func visit(_ j: Int) { if kinds[j] == k, number[j] < 0 { number[j] = n; open.append(j) } }
                if x > 0 { visit(i - 1) }
                if x < w - 1 { visit(i + 1) }
                if y > 0 { visit(i - w) }
                if y < h - 1 { visit(i + w) }
            }
            sizes.append(size)
        }
        return (number, sizes)
    }

    /// Weights 1 2 1 both ways, which makes slanted lines of pixel stairs.
    static func softened(_ m: [Bool], _ w: Int, _ h: Int) -> [Float] {
        var rows = [Float](repeating: 0, count: w * h), out = rows
        @inline(__always) func at(_ x: Int, _ y: Int) -> Float { m[y * w + min(w - 1, max(0, x))] ? 1 : 0 }
        for y in 0..<h { for x in 0..<w { rows[y * w + x] = (at(x - 1, y) + 2 * at(x, y) + at(x + 1, y)) / 4 } }
        for y in 0..<h { for x in 0..<w { out[y * w + x] = (rows[max(0, y - 1) * w + x] + 2 * rows[y * w + x] + rows[min(h - 1, y + 1) * w + x]) / 4 } }
        return out
    }
}
