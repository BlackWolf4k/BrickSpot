import Foundation
import simd

/// The new surfaces of a building drawing, ready to be explained by whole parts.
final class Scene: @unchecked Sendable {
    /// What a pixel is, packed into one number: brightness, clear side, what it shows, and which new face it belongs to.
    enum What { static let paper: UInt32 = 0, overlay: UInt32 = 1, covered: UInt32 = 2, ink: UInt32 = 3, small: UInt32 = 4, large: UInt32 = 5, cap: UInt32 = 6 }

    struct NewFace: Sendable { var face: Int, group: Int, area: Float, samples: [SIMD2<Int16>], bounds: PixelRect }
    struct Anchor: Sendable { var group: Int, area: Float, bounds: PixelRect, sides: [(kind: UInt8, box: PixelRect)] }

    let width: Int, height: Int
    let pixels: UnsafeMutablePointer<UInt32>
    /// New faces, largest first.
    let faces: [NewFace]
    /// New pieces as found so far, which show where parts may lie.
    let anchors: [Anchor]
    /// For every new face, which of the step's parts have its colour.
    let fitting: [[Bool]]
    /// Brightness of a level surface of each new face's plastic; 0 when unknown.
    let light: [Float]
    /// Faces of one piece share a colour; equal numbers mean equal colours.
    let tint: [Int]
    let mirrored: Bool
    /// Number of the red outline around each new face; 0 is none.
    let area: [Int]
    /// How much larger than usual the drawing is.
    let zoom: Float
    /// Where two new faces meet; `a` and `b` are their positions in `faces`.
    struct Border: Sendable { var a: Int32, b: Int32, x: Int16, y: Int16 }
    let borders: [Border]
    /// The lines of the drawing.
    let plate: FitPlate

    /// `candidates` lists for every group the step's parts (by position) that have its colour; empty for old groups.
    init(_ a: DrawingAnalysis, candidates: [[Int]], lights: [Float], tints: [Int], partCount: Int, scale: Float, zoom: Float = 1) {
        let map = a.faces, w = map.width, h = map.height, groups = a.groups
        width = w; height = h
        plate = a.plate
        self.zoom = zoom
        mirrored = groups.camera.mirrored
        let cap = Float.pi * View.studRadius * View.studRadius * 3.96 * scale * scale * zoom * zoom
        let chosen = map.faces.indices.filter { !candidates[groups.groupOfFace[$0]].isEmpty && map.faces[$0].color.luma >= InkMap.inkLuma }.sorted { map.faces[$0].area > map.faces[$1].area }
        var number = [Int32](repeating: -1, count: map.faces.count)
        for (k, f) in chosen.enumerated() { number[f] = Int32(k) }
        var samples = [[SIMD2<Int16>]](repeating: [], count: chosen.count)
        for (k, f) in chosen.enumerated() { samples[k].reserveCapacity(map.faces[f].area / 4 + 4) }
        // What each face counts as.
        let code: [UInt32] = map.faces.indices.map { f in
            guard number[f] >= 0 else { return candidates[groups.groupOfFace[f]].isEmpty ? What.covered << 10 : What.ink << 10 }
            var v = UInt32(map.faces[f].color.luma) | UInt32(number[f]) << 13
            if groups.isStud[f] != nil { return v | What.cap << 10 }
            v |= (Float(map.faces[f].area) > 1.7 * cap ? What.large : What.small) << 10
            if let k = groups.surfaceOfFace[f], let shape = groups.surfaces[k].shape, shape.fill > 0.9, Float(groups.surfaces[k].area) > 1.2 * cap, min(shape.size.x, shape.size.y) > 2.2 {
                v |= UInt32(shape.plane == .top ? 1 : shape.plane == .left ? 2 : 3) << 8
            }
            return v
        }
        pixels = .allocate(capacity: w * h)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, near = Int(a.graph.nearest[i])
            if a.map.overlay[i] { pixels[i] = What.overlay << 10; continue }
            guard near > 0 else { pixels[i] = What.paper << 10; continue }
            let f = Int(map.labels[i])
            if f > 0 {
                pixels[i] = code[f - 1]
                if number[f - 1] >= 0, x % Stencil.grain == 0, y % Stencil.grain == 0 { samples[Int(number[f - 1])].append(SIMD2(Int16(x), Int16(y))) }
            } else { pixels[i] = (candidates[groups.groupOfFace[near - 1]].isEmpty ? What.covered : What.ink) << 10 }
        } }
        faces = chosen.enumerated().map { NewFace(face: $1, group: groups.groupOfFace[$1], area: Float(map.faces[$1].area), samples: samples[$0], bounds: map.faces[$1].bounds) }
        fitting = faces.map { f in var v = [Bool](repeating: false, count: partCount); for c in candidates[f.group] { v[c] = true }; return v }
        light = faces.map { lights[$0.group] }
        tint = faces.map { tints[$0.group] }
        let areas = Self.outlined(a) { !candidates[groups.groupOfFace[$0]].isEmpty }
        area = faces.map { areas[$0.face] }
        var meets: [Border] = []
        for y in 0..<(h - 1) { for x in 0..<(w - 1) {
            let i = y * w + x, p = a.graph.nearest[i]
            guard p > 0, number[Int(p) - 1] >= 0 else { continue }
            for j in [i + 1, i + w] { let q = a.graph.nearest[j]; if q > 0, q != p, number[Int(q) - 1] >= 0 { meets.append(Border(a: number[Int(p) - 1], b: number[Int(q) - 1], x: Int16(x), y: Int16(y))); break } }
        } }
        borders = meets

        var extent: [Int: (PixelRect, Float)] = [:]
        for f in chosen {
            let g = groups.groupOfFace[f], b = map.faces[f].bounds
            guard let (o, area) = extent[g] else { extent[g] = (b, Float(map.faces[f].area)); continue }
            let x = min(o.x, b.x), y = min(o.y, b.y)
            extent[g] = (PixelRect(x: x, y: y, width: max(o.maxX, b.maxX) - x, height: max(o.maxY, b.maxY) - y), area + Float(map.faces[f].area))
        }
        anchors = extent.filter { $0.value.1 >= 36 }.sorted { ($0.value.1, $0.key) > ($1.value.1, $1.key) }.map { g, v in
            let sides = groups.surfaces.filter { $0.group == g && $0.area > 36 }.sorted { $0.area > $1.area }.prefix(3).map { s -> (kind: UInt8, box: PixelRect) in
                let xs = s.outline.points.map(\.x), ys = s.outline.points.map(\.y)
                // The outline ink around a side belongs to it.
                let box = PixelRect(x: Int(xs.min() ?? 0) - 1, y: Int(ys.min() ?? 0) - 1, width: Int((xs.max() ?? 0) - (xs.min() ?? 0)) + 2, height: Int((ys.max() ?? 0) - (ys.min() ?? 0)) + 2)
                guard let shape = s.shape, shape.fill > 0.85, s.area > 90 else { return (0, box) }
                return (shape.plane == .top ? PartView.Kind.top : shape.plane == .left ? PartView.Kind.left : PartView.Kind.right, box)
            }
            return Anchor(group: g, area: v.1, bounds: PixelRect(x: v.0.x - 1, y: v.0.y - 1, width: v.0.width + 2, height: v.0.height + 2), sides: Array(sides))
        }
    }

    /// Numbers the areas that red lines go around, from 1, and tells for every face which of them it lies in. Only faces that `isNew` picks count.
    private static func outlined(_ a: DrawingAnalysis, isNew: (Int) -> Bool) -> [Int] {
        let faces = a.faces.faces, young = faces.indices.map(isNew)
        var root = Array(faces.indices)
        func top(_ f: Int) -> Int { var f = f; while root[f] != f { root[f] = root[root[f]]; f = root[f] }; return f }
        // Faces that touch without a red line between them belong together.
        for e in a.graph.edges where e.a > 0 && young[Int(e.a) - 1] && young[Int(e.b) - 1] && e.plain > max(3, e.red) { root[top(Int(e.a) - 1)] = top(Int(e.b) - 1) }
        var red = [Float](repeating: 0, count: faces.count), all = red, size = [Int](repeating: 0, count: faces.count)
        for f in faces.indices where young[f] { size[top(f)] += faces[f].area }
        for e in a.graph.edges {
            let p = e.a > 0 && young[Int(e.a) - 1] ? top(Int(e.a) - 1) : -1, q = young[Int(e.b) - 1] ? top(Int(e.b) - 1) : -1
            guard p != q else { continue }
            for k in [p, q] where k >= 0 { red[k] += e.red; all[k] += e.red + e.plain }
        }
        var number = [Int](repeating: 0, count: faces.count), count = 0
        for f in faces.indices where young[f] && top(f) == f && size[f] >= smallestArea && red[f] > mostlyRed * all[f] { count += 1; number[f] = count }
        return faces.indices.map { young[$0] ? number[top($0)] : 0 }
    }

    /// An area that is new shows at least so many pixels, and so much of its border is red.
    private static let smallestArea = 60, mostlyRed: Float = 0.6

    deinit { pixels.deallocate() }

    /// For every kind of side, where one of a part may be seen: 2 where the drawing shows its colour in the right shade, 1 where a line runs. Half resolution.
    func fill(for part: Int, light: Float) -> [[UInt8]] {
        let w = plate.width, h = plate.height
        var out = [[UInt8]](repeating: [UInt8](repeating: 0, count: w * h), count: 7)
        let ok = fitting.map { $0[part] }
        let range = [(1, Float(1)), (2, mirrored ? 0.956 : 0.925), (3, mirrored ? 1.018 : 1.035)].map { k, f -> (Int, ClosedRange<Float>) in let e = light * f, d = max(4, e * 0.034); return (k, light > 0 ? (e - d)...(e + d) : 0...255) }
        for y in 0..<min(h, height / 2) { for x in 0..<min(w, width / 2) {
            let v = pixels[(2 * y + 1) * width + 2 * x + 1], what = v >> 10 & 7, i = y * w + x
            switch what {
            case What.overlay, What.ink: for k in 1...6 { out[k][i] = 1 }
            case What.small, What.large, What.cap:
                guard ok[Int(v >> 13)] else { continue }
                let l = Float(v & 255), side = Int(v >> 8 & 3)
                for (k, r) in range where r.contains(l) && (side == 0 || side == k) && what != What.cap { out[k][i] = 2 }
                out[4][i] = 2; out[6][i] = 2
                if what != What.large { out[5][i] = 2 }
            default: break
            }
        } }
        return out
    }

    /// Where parts may lie to explain just these faces.
    func anchor(of list: [Int]) -> Anchor? {
        guard let first = list.first else { return nil }
        var all: PixelRect?, sides: [(kind: UInt8, box: PixelRect)] = [], area: Float = 0
        for f in list {
            guard let p = faces[f].samples.first else { continue }
            var x0 = p.x, x1 = p.x, y0 = p.y, y1 = p.y
            for q in faces[f].samples { x0 = min(x0, q.x); x1 = max(x1, q.x); y0 = min(y0, q.y); y1 = max(y1, q.y) }
            let b = PixelRect(x: Int(x0) - 2, y: Int(y0) - 2, width: Int(x1 - x0) + 5, height: Int(y1 - y0) + 5)
            area += faces[f].area
            if faces[f].area > 60, sides.count < 4 { sides.append((0, b)) }
            guard let o = all else { all = b; continue }
            let x = min(o.x, b.x), y = min(o.y, b.y)
            all = PixelRect(x: x, y: y, width: max(o.maxX, b.maxX) - x, height: max(o.maxY, b.maxY) - y)
        }
        guard let all else { return nil }
        // Faces of one side lie next to each other when studs cut it up.
        return Anchor(group: faces[first].group, area: area, bounds: all, sides: sides + [(0, all)])
    }
}

/// Explains the new surfaces of a drawing with the parts its step calls for.
struct SceneSolver: Sendable {
    /// One part laid over the drawing.
    struct Placement: Sendable {
        /// Position in the step's list of parts.
        var part: Int
        /// How believable it is, in units of log-probability; 0 is a perfect fit.
        var score: Float
        /// New faces it explains, as positions in the scene's list.
        var faces: [Int]
        var bits: SIMD4<UInt64>
        /// The same without slivers, which neighbours may share.
        var core: SIMD4<UInt64>
        var x: Int, y: Int, view: Int
        var visible: Float
        /// Set if the part's exact shape lies on the lines of the drawing.
        var pose: Pose?
    }

    /// The exact shape of a part where it lies in a drawing.
    final class Pose: Sendable {
        let entry: Int, fit: FitPlate.Fit, stencil: Stencil
        init(entry: Int, fit: FitPlate.Fit, stencil: Stencil) { self.entry = entry; self.fit = fit; self.stencil = stencil }
    }

    struct Piece: Sendable {
        /// Faces of the drawing (not of the scene) that belong to it.
        var faces: [Int]
        /// Positions in the step's list of parts, best first, and how much worse each is than the first.
        var ranking: [(part: Int, loss: Float)]
        /// A part was found whose outline explains the piece.
        var isExplained: Bool
        var area: Float
        /// How believable that part is where it lies; 0 is a perfect fit.
        var fit: Float = -.infinity
        /// Where exactly it lies.
        var pose: Pose?
    }

    /// A part the step calls for.
    struct Wanted: Sendable {
        var entry: Int, quantity: Int
        /// How many of them earlier drawings of the step have shown already. They may show up again, but others are more likely.
        var seen = 0
    }

    let store: StencilStore
    /// Bodies that do not look like their picture cannot be trusted from other sides.
    let isKnown: [Bool]
    /// Area each part's picture would have at the size of the drawings.
    let pictureArea: [Float]

    /// Cost of taking a piece for a part although no outline fits.
    private func unexplained(_ area: Float, _ entry: Int) -> Float {
        // Parts that show only a small bit of themselves are as unlikely here as anywhere else.
        (isKnown[entry] ? 5 : 2.2 + Self.covering(min(1, area / (0.6 * pictureArea[entry])))) + min(4, area / 400)
    }

    /// Cost of taking something for older than the step although it looks new. The parts of the step come first.
    private func older(_ area: Float) -> Float { 6.5 + min(4, area / 400) }

    /// Cost of leaving a red outline without a piece.
    private static let emptyCost: Float = 4

    /// Cost of being partly hidden. Most new pieces are drawn in full view.
    private static func covering(_ visible: Float) -> Float { visible > 0.94 ? 0 : visible > 0.6 ? 2.4 * (0.94 - visible) / 0.34 : 2.4 + 0.55 * log(0.6 / max(0.01, visible)) }

    func solve(_ scene: Scene, parts: [Wanted]) -> [Piece] {
        guard !scene.faces.isEmpty else { return [] }
        // The largest outline each part can have here.
        let sizes = parts.map { p in store.stencils(of: p.entry, mirrored: scene.mirrored, zoom: scene.zoom).map { SIMD2($0.boxes[0].box.width + 4, $0.boxes[0].box.height + 4) } }
        // Several pieces of one colour, like the tiles of a floor, can look like a single one. Each of their faces may be a piece of its own.
        var anchors = scene.anchors
        for a in scene.anchors where !parts.indices.contains(where: { p in sizes[p].contains { a.bounds.width <= $0.x && a.bounds.height <= $0.y } }) {
            anchors += scene.faces.indices.filter { scene.faces[$0].group == a.group && scene.faces[$0].area > 150 }.prefix(24).compactMap { scene.anchor(of: [$0]) }
        }
        let options = placements(scene, parts, at: anchors, known: exact(scene, parts))
        let (pieces, left) = solve(scene, parts, options, sizes)
        // Pieces that were grouped together hide each other's corners; look again at what remained.
        let rest = left.compactMap { scene.anchor(of: $0) }.filter { $0.area > 120 }
        guard !rest.isEmpty else { return pieces }
        let more = placements(scene, parts, at: rest, known: options)
        return more.count > options.count ? solve(scene, parts, more, sizes).pieces : pieces
    }

    /// The best explanation, and the faces no outline explains, piece by piece.
    private func solve(_ scene: Scene, _ parts: [Wanted], _ options: [Placement], _ sizes: [[SIMD2<Int>]]) -> (pieces: [Piece], left: [[Int]]) {
        let count = min(256, scene.faces.count)
        var byFace = [[Int]](repeating: [], count: count)
        for (k, o) in options.enumerated() { for f in o.faces where f < count { byFace[f].append(k) } }
        for f in 0..<count { byFace[f].sort { options[$0].score > options[$1].score }; byFace[f] = Array(byFace[f].prefix(14)) }
        let search = Search(scene: scene, parts: parts, options: options, byFace: byFace, count: count, sizes: sizes, unexplained: { unexplained($0 / (scene.zoom * scene.zoom), parts[$1].entry) }, older: { older($0 / (scene.zoom * scene.zoom)) },
                            oneEach: Set(scene.area).subtracting([0]).count == parts.reduce(0) { $0 + $1.quantity - $1.seen })
        guard let best = search.run(first: nil, width: 40) else { return ([], []) }

        var pieces: [Piece] = [], left: [[Int]] = []
        func alternatives(_ face: Int, _ own: Int?) -> [(part: Int, loss: Float)] {
            var totals: [Int: Float] = [:]
            if let own { totals[own] = search.value(best) }
            for p in parts.indices where p != own && scene.fitting[face][p] {
                var top = -Float.infinity
                for k in byFace[face].filter({ options[$0].part == p }).prefix(3) { if let r = search.run(first: .part(k), width: 8) { top = max(top, search.value(r)) } }
                if let r = search.run(first: .free(face, p), width: 8) { top = max(top, search.value(r)) }
                totals[p] = top
            }
            let order = totals.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }
            return order.map { ($0.key, (order.first?.value ?? 0) - $0.value) }
        }
        // Left-over bits inside the outline of a part that was found belong to it.
        var picks = best.picks, extra: [Int: [Int]] = [:]
        picks.removeAll { step in
            guard case .free(let face, _) = step else { return false }
            let mine = best.freeFaces[face] ?? [face], samples = mine.flatMap { scene.faces[$0].samples }
            var owner: Int?, most: Float = 0.62
            for case .part(let k) in best.picks where scene.tint[options[k].faces[0]] == scene.tint[face] {
                let share = coverage(options[k], samples, scene, parts)
                if share > most { most = share; owner = k }
            }
            guard let owner else { return false }
            extra[owner, default: []] += mine
            return true
        }
        for step in picks {
            switch step {
            case .part(let k):
                let o = options[k], main = o.faces[0], mine = o.faces + (extra[k] ?? [])
                pieces.append(Piece(faces: mine.map { scene.faces[$0].face }, ranking: alternatives(main, o.part), isExplained: true, area: mine.reduce(0) { $0 + scene.faces[$1].area }, fit: o.score, pose: o.pose))
            case .free(let face, let part):
                let mine = best.freeFaces[face] ?? [face]
                left.append(mine)
                pieces.append(Piece(faces: mine.map { scene.faces[$0].face }, ranking: alternatives(face, part), isExplained: false, area: mine.reduce(0) { $0 + scene.faces[$1].area }))
            case .older(let face): left.append(best.freeFaces[face] ?? [face])
            }
        }
        return (pieces, left)
    }

    /// Share of some pixels that lies inside a placed part.
    private func coverage(_ o: Placement, _ samples: [SIMD2<Int16>], _ scene: Scene, _ parts: [Wanted]) -> Float {
        let s = o.pose?.stencil ?? store.stencils(of: parts[o.part].entry, mirrored: scene.mirrored, zoom: scene.zoom)[o.view]
        var inside = 0
        for p in samples {
            let x = Int(p.x) - o.x, y = Int(p.y) - o.y
            if x >= 0, y >= 0, x < s.width, y < s.height, s.reach[y * s.width + x] { inside += 1 }
        }
        return Float(inside) / Float(max(1, samples.count))
    }

    // MARK: Choosing

    enum Pick: Sendable {
        /// A part with its outline, a face taken for a part without one, or a face that was there before the step.
        case part(Int), free(Int, Int), older(Int)
    }

    /// Finds the set of parts that together explain the new faces best, each used no more often than the step says.
    private struct Search {
        let scene: Scene, parts: [Wanted], options: [Placement], byFace: [[Int]], count: Int, sizes: [[SIMD2<Int>]], unexplained: (Float, Int) -> Float, older: (Float) -> Float
        /// There are as many red outlines as pieces, so most likely there is one in each.
        let oneEach: Bool

        struct State {
            var used = SIMD4<UInt64>(repeating: 0), core = SIMD4<UInt64>(repeating: 0), left: [Int16], total: Float = 0, picks: [Pick] = [], freeFaces: [Int: [Int]] = [:]
            /// Red outlines with a piece in them, and those that have only shown something older so far.
            var filled = Set<Int>(), empty = Set<Int>()
            /// Two pieces lie in one outline, and what it has cost to take something inside an outline for older.
            var pieces = 0, hasPair = false, rest: Float = 0
            mutating func fill(_ areas: some Sequence<Int>) {
                let mine = Set(areas).subtracting([0])
                pieces += 1
                if !filled.isDisjoint(with: mine) { hasPair = true }
                filled.formUnion(mine)
                empty.subtract(mine)
            }
        }

        func value(_ s: State) -> Float {
            // Whatever a red outline goes around is new, so there has to be a piece in it. With one in each, everything else in there belongs to them.
            s.total - SceneSolver.emptyCost * Float(s.empty.count) + (oneEach && !s.hasPair && s.empty.isEmpty && s.pieces == s.filled.count ? s.rest : 0)
        }

        func bit(_ f: Int) -> SIMD4<UInt64> { var v = SIMD4<UInt64>(repeating: 0); v[f >> 6] = 1 << UInt64(f & 63); return v }
        func has(_ s: SIMD4<UInt64>, _ f: Int) -> Bool { s[f >> 6] >> UInt64(f & 63) & 1 == 1 }

        /// What it costs that two parts both explain some faces. Narrow ones along the border can go either way, others cannot.
        func sharing(_ faces: SIMD4<UInt64>) -> Float? {
            var area: Float = 0
            for k in 0..<4 {
                var bits = faces[k]
                while bits != 0 {
                    let a = scene.faces[k << 6 + bits.trailingZeroBitCount].area / (scene.zoom * scene.zoom)
                    guard a < 170 else { return nil }
                    area += a
                    bits &= bits - 1
                }
            }
            return area < 260 ? area / 70 : nil
        }

        func apply(_ s: State, _ p: Pick) -> State? {
            var t = s
            /// Uses up a face and the rest of the piece it was grouped with, as far as the part can reach.
            func claim(_ f: Int, _ part: Int? = nil) -> Float {
                var box = scene.faces[f].bounds, mine: [Int] = []
                for m in 0..<count where !has(s.used, m) && (m == f || scene.faces[m].group == scene.faces[f].group) {
                    if let part, m != f {
                        let u = box.union(scene.faces[m].bounds)
                        guard sizes[part].contains(where: { u.width <= $0.x && u.height <= $0.y }) else { continue }
                        box = u
                    }
                    mine.append(m)
                }
                for m in mine { t.used |= bit(m); t.core |= bit(m) }
                t.freeFaces[f] = mine
                return mine.reduce(0) { $0 + scene.faces[$1].area }
            }
            switch p {
            case .part(let k):
                let o = options[k]
                guard s.left[o.part] > 0, let shared = sharing(o.core & s.core) else { return nil }
                t.used |= o.bits
                t.core |= o.core
                t.total += o.score - shared - (Int(s.left[o.part]) > parts[o.part].seen ? 0 : 1)
                t.left[o.part] -= 1
                t.fill(o.faces.lazy.map { scene.area[$0] })
            case .free(let f, let part):
                guard s.left[part] > 0 else { return nil }
                t.total -= unexplained(claim(f, part), part) + (Int(s.left[part]) > parts[part].seen ? 0 : 1.5)
                t.left[part] -= 1
                t.fill(t.freeFaces[f]!.lazy.map { scene.area[$0] })
            case .older(let f):
                let a = claim(f), cost = older(a)
                t.total -= cost
                guard scene.area[f] > 0 else { break }
                t.rest += cost - a / (scene.zoom * scene.zoom) / 150
                if !t.filled.contains(scene.area[f]) { t.empty.insert(scene.area[f]) }
            }
            t.picks.append(p)
            return t
        }

        func run(first: Pick?, width: Int) -> State? {
            let start = State(left: parts.map { Int16($0.quantity) })
            guard let begin = first == nil ? start : apply(start, first!) else { return nil }
            var beam = [begin]
            for f in 0..<count where scene.faces[f].area >= 30 {
                var next: [State] = []
                for s in beam {
                    if has(s.used, f) { next.append(s); continue }
                    for k in byFace[f] { if let t = apply(s, .part(k)) { next.append(t) } }
                    // Without a fitting outline, the most likely part of this colour stands in.
                    var free: State?
                    for p in parts.indices where scene.fitting[f][p] { if let t = apply(s, .free(f, p)), value(t) > (free.map(value) ?? -.infinity) { free = t } }
                    if let free { next.append(free) }
                    if let t = apply(s, .older(f)) { next.append(t) }
                }
                if next.count > width { next.sort { value($0) > value($1) }; next.removeSubrange(width...) }
                beam = next
            }
            return beam.max { value($0) < value($1) }
        }
    }

    // MARK: Placing

    /// Every believable way to lay the step's parts over the new pieces.
    func placements(_ scene: Scene, _ parts: [Wanted], at anchors: [Scene.Anchor], known: [Placement] = []) -> [Placement] {
        var out = known
        for (p, part) in parts.enumerated() {
            guard scene.fitting.contains(where: { $0[p] }) else { continue }
            let stencils = store.stencils(of: part.entry, mirrored: scene.mirrored, zoom: scene.zoom)
            for a in anchors {
                guard let f = scene.faces.firstIndex(where: { $0.group == a.group }), scene.fitting[f][p] else { continue }
                let ok = scene.fitting.indices.map { scene.fitting[$0][p] && scene.tint[$0] == scene.tint[f] }
                var mine: [Placement] = []
                for (v, s) in stencils.enumerated() {
                    // Skip views that could only show a small part of the piece.
                    guard let at = place(s, a, scene, ok, scene.light[f]) else { continue }
                    var none: [Int]?
                    guard var q = account(s, at, scene, ok, scene.light[f], like: &none) else { continue }
                    q.part = p; q.view = v
                    q.score -= s.rarity + (s.isExact ? Self.looseCost : 0)
                    mine.append(q)
                }
                mine.sort { $0.score > $1.score }
                for m in mine.prefix(4) where m.score > -9 {
                    if let i = out.firstIndex(where: { $0.part == m.part && $0.bits == m.bits }) { if out[i].score < m.score { out[i] = m } } else { out.append(m) }
                }
            }
        }
        return out
    }

    /// What it costs to lay an exact shape somewhere without its lines agreeing.
    private static let looseCost: Float = 3

    /// Lays the exact shapes of the step's parts over the lines and colours of the drawing.
    func exact(_ scene: Scene, _ parts: [Wanted]) -> [Placement] {
        var out: [Placement] = []
        for (p, part) in parts.enumerated() {
            let sights = store.sights.sights(of: part.entry, mirrored: scene.mirrored)
            let faces = scene.faces.indices.filter { scene.fitting[$0][p] }
            guard !sights.isEmpty, let first = faces.first, let mesh = store.sights.meshes[part.entry] else { continue }
            let box = faces.dropFirst().reduce(scene.faces[first].bounds) { $0.union(scene.faces[$1].bounds) }, light = scene.light[first], ok = scene.fitting.map { $0[p] }, isClear = store.isClear[part.entry]
            let area = PixelRect(x: box.x - 14, y: box.y - 14, width: box.width + 28, height: box.height + 28)
            let spots = scene.plate.search(sights, in: area, zooms: scene.zoom * (scene.plate.camera.nearness > 0 ? 0.9 : 0.93)...scene.zoom * (scene.plate.camera.nearness > 0 ? 1.12 : 1.08), fill: scene.fill(for: p, light: isClear ? 0 : light), least: 0.42, limit: 64)
            var fits: [FitPlate.Fit] = []
            for s in spots {
                let f = scene.plate.refined(s, sights[s.sight], usual: scene.zoom, slack: 0.04)
                if f.share > 0.3, !fits.contains(where: { $0.sight == f.sight && simd_distance($0.at, f.at) < 1.5 }) { fits.append(f) }
            }
            fits.sort { $0.share > $1.share }
            var mine: [Placement] = []
            for f in fits.prefix(20) {
                let sight = sights[f.sight], (view, corner) = PartView.laid(mesh, sight, f, camera: scene.plate.camera)
                let s = Stencil(view, isUpright: sight.turn.isUpright, showsUnderside: sight.showsUnderside, isExact: true, tolerance: 2), at = SIMD2(Int32(corner.x + s.corner.x), Int32(corner.y + s.corner.y))
                var like: [Int]? = []
                guard var q = account(s, at, scene, ok, light, isLoose: false, isClear: isClear, like: &like) else { continue }
                q.part = p; q.view = f.sight
                q.score -= s.rarity + lineCost(scene, sight, f, s, at, q.faces, like: like!, isClear: isClear, habit: store.sights.habits[part.entry])
                q.pose = Pose(entry: part.entry, fit: f, stencil: s)
                mine.append(q)
            }
            mine.sort { $0.score > $1.score }
            for m in mine.prefix(10) where m.score > -9 { out.append(m) }
        }
        return out
    }

    /// What it costs that lines of the part are not drawn although they should be in view, and that lines are drawn where it has none.
    private func lineCost(_ scene: Scene, _ sight: PartSight, _ f: FitPlate.Fit, _ s: Stencil, _ at: SIMD2<Int32>, _ mine: [Int], like: [Int], isClear: Bool, habit: LineHabit) -> Float {
        // How much a line counts next to each face.
        var isMine = [Float](repeating: 0, count: scene.faces.count)
        for f in like { isMine[f] = 0.6 }
        for f in mine { isMine[f] = 1 }
        let plate = scene.plate, w = scene.width, h = scene.height
        /// The part's own surface shows at a pixel.
        func shows(_ q: SIMD2<Float>) -> Float {
            let x = Int(q.x), y = Int(q.y)
            guard x >= 0, y >= 0, x < w, y < h else { return 0 }
            let v = scene.pixels[y * w + x]
            return v >> 10 & 7 >= Scene.What.small ? isMine[Int(v >> 13)] : 0
        }
        var isKnown = [Bool](repeating: false, count: s.width * s.height), seen: Float = 0, missing: Float = 0
        let step = max(1, sight.samples.count / 400)
        for k in stride(from: 0, to: sight.samples.count, by: 1) {
            let x = sight.samples[k], q = plate.camera.place(x.at, from: f.at, zoom: f.zoom), cx = Int(q.x) - Int(at.x), cy = Int(q.y) - Int(at.y)
            for yy in max(0, cy - 2)...max(0, min(s.height - 1, cy + 2)) { for xx in max(0, cx - 2)...max(0, min(s.width - 1, cx + 2)) { isKnown[yy * s.width + xx] = true } }
            guard k % step == 0 else { continue }
            let v = simd_normalize(plate.camera.direction(x.along, at: q)), side = SIMD2(-v.y, v.x) * 2.6
            let weight = max(shows(q + side), shows(q - side))
            guard weight > 0 else { continue }
            let px = Int(q.x), py = Int(q.y)
            // Nobody knows what is under a red outline or an arrow.
            if px >= 0, py >= 0, px < w, py < h, scene.pixels[py * w + px] >> 10 & 7 == Scene.What.overlay { continue }
            let length = x.length * Float(step) * weight
            seen += length
            if plate.lines.offset(from: q, along: v, reach: 1.8) == nil { missing += length }
        }
        var stray: Float = 0
        for y in 0..<s.height { for x in 0..<s.width where !isKnown[y * s.width + x] && s.room[y * s.width + x] >= 2 {
            let X = x + Int(at.x), Y = y + Int(at.y)
            guard X > 1, Y > 1, X < w - 2, Y < h - 2 else { continue }
            let k = plate.lines.number[Y * w + X]
            guard k >= 0, !plate.lines.points[Int(k)].isOverlay else { continue }
            let p = plate.lines.points[Int(k)], side = SIMD2(-p.along.y, p.along.x) * 2.6
            stray += min(shows(p.at + side), shows(p.at - side))
        } }
        guard seen > 0 else { return 0 }
        // In pixels at the usual size. More lines say more, but beyond a point they only repeat how the shape and the print differ.
        let scale = simd_length(plate.camera.axes[2]), drawn = seen * scale, weight = min(45, 0.13 * drawn)
        let gone = max(0, missing / seen - min(0.4, habit.missing) - 0.05 - 6 / drawn)
        // Through clear plastic, lines behind it show as well, and its own are pale.
        if isClear { return min(6, 0.6 * weight * max(0, gone - 0.1)) }
        return min(9, weight * gone) + min(9, weight * max(0, stray / f.zoom / drawn - min(0.3, habit.stray) - 0.03 - 6 / drawn))
    }

    private struct Count { var good: Int32 = 0, paper: Int32 = 0, conflict: Int32 = 0, hidden: Int32 = 0
        var value: Int32 { 20 * good - 40 * paper - 3 * (conflict + hidden) } }

    /// Slides a stencil to where it agrees best with the drawing near one piece.
    private func place(_ s: Stencil, _ a: Scene.Anchor, _ scene: Scene, _ ok: [Bool], _ light: Float) -> SIMD2<Int32>? {
        var starts: [SIMD2<Int32>] = []
        func add(_ m: PixelRect, _ b: PixelRect) {
            func put(_ x: Int, _ y: Int) {
                let p = SIMD2(Int32(x), Int32(y))
                if !starts.contains(where: { abs($0.x - p.x) <= 1 && abs($0.y - p.y) <= 1 }) { starts.append(p) }
            }
            put(b.x - m.x, b.y - m.y); put(b.maxX - m.maxX, b.maxY - m.maxY)
            if abs(b.width - m.width) > 2 || abs(b.height - m.height) > 2 { put(b.x - m.x, b.maxY - m.maxY); put(b.maxX - m.maxX, b.y - m.y) }
        }
        for side in a.sides { for b in s.boxes.dropFirst() where side.kind == b.kind || side.kind == 0 { add(b.box, side.box) } }
        if starts.isEmpty || s.isPicture { add(s.boxes[0].box, a.bounds) }
        let mirrored = scene.mirrored, slack: (Float) -> Float = { max(4, $0 * 0.034) }
        // Brightness allowed for each kind of side.
        var low = SIMD8<Int32>(repeating: 0), high = SIMD8<Int32>(repeating: 255)
        if light > 0 { for (kind, f) in [(1, Float(1)), (2, mirrored ? 0.956 : 0.925), (3, mirrored ? 1.018 : 1.035)] { low[kind] = Int32(light * f - slack(light * f)); high[kind] = Int32(light * f + slack(light * f) + 0.5) } }
        return ok.withUnsafeBufferPointer { ok in s.samples.withUnsafeBufferPointer { samples in
            func value(_ at: SIMD2<Int32>) -> Int32 { Self.count(samples, at, scene, ok, low, high).value }
            var best = starts[0], top = Int32.min
            var ranked: [(Int32, SIMD2<Int32>)] = starts.map { (value($0), $0) }
            ranked.sort { $0.0 > $1.0 }
            for start in ranked.prefix(2) {
                var here = start
                for step in [Int32(2), 1] {
                    for _ in 0..<4 {
                        let from = here
                        for d in [SIMD2<Int32>(step, 0), SIMD2(-step, 0), SIMD2(0, step), SIMD2(0, -step)] { let v = value(from.1 &+ d); if v > here.0 { here = (v, from.1 &+ d) } }
                        if here.0 == from.0 { break }
                    }
                }
                if here.0 > top { top = here.0; best = here.1 }
            }
            return top > 0 ? best : nil
        } }
    }

    @inline(__always)
    private static func count(_ samples: UnsafeBufferPointer<Stencil.Sample>, _ at: SIMD2<Int32>, _ scene: Scene, _ ok: UnsafeBufferPointer<Bool>, _ low: SIMD8<Int32>, _ high: SIMD8<Int32>, isClear: Bool = false, _ visit: ((Int, Bool, UInt8, UInt32) -> Void)? = nil) -> Count {
        var c = Count()
        let w = scene.width, h = scene.height, px = scene.pixels
        for p in samples {
            let x = Int(p.x) + Int(at.x), y = Int(p.y) + Int(at.y)
            guard x >= 0, y >= 0, x < w, y < h else { c.paper += 1; continue }
            let v = px[y * w + x], what = v >> 10 & 7
            if what == Scene.What.paper { c.paper += 1; continue }
            if what == Scene.What.overlay || what == Scene.What.ink { continue }
            if what == Scene.What.covered { c.hidden += 1; continue }
            let face = Int(v >> 13)
            guard ok[face] else { c.hidden += 1; continue }
            var agrees = true
            if isClear {} else if what == Scene.What.cap { agrees = p.kind >= PartView.Kind.cap }
            else if p.kind >= PartView.Kind.cap { agrees = what == Scene.What.small }
            else {
                let l = Int32(v & 255), side = UInt8(v >> 8 & 3)
                if p.luma > 0 { agrees = abs(l - Int32(p.luma)) <= 5 + l / 30 } else {
                    agrees = l >= low[Int(p.kind)] && l <= high[Int(p.kind)]
                    if agrees, side != 0, p.kind <= PartView.Kind.right, side != p.kind { agrees = false }
                }
            }
            if agrees { c.good += 1 } else { c.conflict += 1 }
            visit?(face, agrees, p.kind, what)
        }
        return c
    }

    /// Cost per pixel of a line that the part does not have there, and of an edge that the drawing does not show.
    private static let strayCost: Float = 0.1, missingCost: Float = 0.25

    /// What it costs that the drawing has lines where the part is smooth, and none where the part has an edge.
    private func lineCost(_ s: Stencil, _ at: SIMD2<Int32>, _ scene: Scene, _ mine: [Int]) -> Float {
        var isMine = [Bool](repeating: false, count: scene.faces.count)
        for f in mine where scene.faces[f].area >= 30 { isMine[f] = true }
        var stray = 0, missing = 0
        for b in scene.borders where isMine[Int(b.a)] && isMine[Int(b.b)] {
            let x = Int(b.x) - Int(at.x), y = Int(b.y) - Int(at.y)
            if x >= 0, y >= 0, x < s.width, y < s.height, s.room[y * s.width + x] >= 4 { stray += 1 }
        }
        let w = scene.width, h = scene.height
        for p in s.lines {
            let x = Int(p.x) + Int(at.x), y = Int(p.y) + Int(at.y)
            guard x >= 2, y >= 2, x < w - 2, y < h - 2 else { continue }
            let first = scene.pixels[y * w + x]
            guard first >> 10 & 7 >= Scene.What.small, isMine[Int(first >> 13)] else { continue }
            // Nothing but the same surface all around.
            var isSmooth = true
            for (dx, dy) in [(-2, 0), (2, 0), (0, -2), (0, 2), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
                let v = scene.pixels[(y + dy) * w + x + dx]
                if v >> 10 & 7 < Scene.What.small || v >> 13 != first >> 13 { isSmooth = false; break }
            }
            if isSmooth { missing += 2 }
        }
        let k = 1 / scene.zoom
        return min(8, Self.strayCost * k * Float(max(0, stray - 4))) + min(6, Self.missingCost * k * Float(max(0, missing - 6)))
    }

    /// Works out which faces a stencil explains where it lies, and how believable that is.
    private func account(_ s: Stencil, _ at: SIMD2<Int32>, _ scene: Scene, _ ok: [Bool], _ light: Float, isLoose: Bool = true, isClear: Bool = false, like: inout [Int]?) -> Placement? {
        let mirrored = scene.mirrored
        var low = SIMD8<Int32>(repeating: 0), high = SIMD8<Int32>(repeating: 255)
        if light > 0 { for (kind, f) in [(1, Float(1)), (2, mirrored ? 0.956 : 0.925), (3, mirrored ? 1.018 : 1.035)] { let e = light * f, d = max(4, e * 0.034); low[kind] = Int32(e - d); high[kind] = Int32(e + d + 0.5) } }
        var agree = [Int: Int32](), disagree = [Int: Int32](), studless = [Int: Int32](), stray = [Int: Int32]()
        let c = ok.withUnsafeBufferPointer { ok in s.samples.withUnsafeBufferPointer { samples in
            Self.count(samples, at, scene, ok, low, high, isClear: isClear) { face, agrees, kind, what in
                if agrees { agree[face, default: 0] += 1; return }
                disagree[face, default: 0] += 1
                if kind == PartView.Kind.cap, what == Scene.What.large { studless[face, default: 0] += 1 }
                if what == Scene.What.cap, kind <= PartView.Kind.right { stray[scene.faces[face].group, default: 0] += 1 }
            }
        } }
        guard !agree.isEmpty else { return nil }
        // A face is flat and whole: a part explains all of it or none.
        var mine: [Int] = [], seen: Int32 = 0, spill: Float = 0
        for (f, n) in agree where n >= 2 * (disagree[f] ?? 0) {
            let all = scene.faces[f].samples
            var inside = 0
            for p in all {
                let x = Int(p.x) - Int(at.x), y = Int(p.y) - Int(at.y)
                if x >= 0, y >= 0, x < s.width, y < s.height, s.reach[y * s.width + x] { inside += 1 }
            }
            guard Float(inside) >= 0.86 * Float(all.count) else { continue }
            mine.append(f); seen += n; spill += Float(all.count - inside)
        }
        guard !mine.isEmpty else { return nil }
        // What has just the shade the part should have there but goes on outside is more likely a neighbour than something in front.
        var alike: Int32 = 0
        if !isLoose { for (f, n) in agree where n >= 2 * (disagree[f] ?? 0) && n > 5 && !mine.contains(f) { like?.append(f); alike += n } }
        let core = mine.filter { scene.faces[$0].area >= 60 * scene.zoom * scene.zoom }
        // Slivers and stud tops inside the outline come along with the faces around them.
        let groups = Set(mine.map { scene.faces[$0].group })
        for (f, face) in scene.faces.enumerated() where face.area < 220 && ok[f] && !mine.contains(f) && groups.contains(face.group) && (disagree[f] ?? 0) == 0 {
            guard let p = face.samples.first else { continue }
            let x = Int(p.x) - Int(at.x), y = Int(p.y) - Int(at.y)
            if x >= 0, y >= 0, x < s.width, y < s.height, s.reach[y * s.width + x] { mine.append(f) }
        }
        mine.sort()
        var bits = SIMD4<UInt64>(repeating: 0)
        for f in mine where f < 256 { bits[f >> 6] |= 1 << UInt64(f & 63) }
        var solid = SIMD4<UInt64>(repeating: 0)
        for f in core.isEmpty ? mine : core where f < 256 { solid[f >> 6] |= 1 << UInt64(f & 63) }
        let total = Float(c.good + c.conflict + c.hidden + alike), visible = Float(seen) / max(1, total)
        // Studs cannot come or go: one that the part has but the drawing does not show on the same surface, or the other way round.
        let perStud = 18 * scene.zoom * scene.zoom, missing = Float(mine.reduce(0) { $0 + (studless[$1] ?? 0) }) / perStud, extra = Float(groups.reduce(0) { $0 + (stray[$1] ?? 0) }) / perStud
        let studs = min(6, 1.3 * missing) + min(5, extra)
        // Paper cannot hide anything; other pieces can.
        var score = -Float(c.paper) * 4 / 25 - Self.covering(visible) - spill * 4 / 60 - studs
        if isLoose, score > -9, !s.room.isEmpty { score -= lineCost(s, at, scene, mine) }
        return Placement(part: 0, score: score, faces: mine, bits: bits, core: solid, x: Int(at.x), y: Int(at.y), view: 0, visible: visible)
    }
}
