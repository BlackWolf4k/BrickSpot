import Foundation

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
    /// How much larger than usual the drawing is.
    let zoom: Float
    /// Where two new faces meet; `a` and `b` are their positions in `faces`.
    struct Border: Sendable { var a: Int32, b: Int32, x: Int16, y: Int16 }
    let borders: [Border]

    /// `candidates` lists for every group the step's parts (by position) that have its colour; empty for old groups.
    init(_ a: DrawingAnalysis, candidates: [[Int]], lights: [Float], tints: [Int], partCount: Int, scale: Float, zoom: Float = 1) {
        let map = a.faces, w = map.width, h = map.height, groups = a.groups
        width = w; height = h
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

    deinit { pixels.deallocate() }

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
        var x: Int, y: Int, view: Int
        var visible: Float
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
        let options = placements(scene, parts, at: anchors)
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
        let search = Search(scene: scene, parts: parts, options: options, byFace: byFace, count: count, sizes: sizes, unexplained: { unexplained($0 / (scene.zoom * scene.zoom), parts[$1].entry) }, older: { older($0 / (scene.zoom * scene.zoom)) })
        guard let best = search.run(first: nil, width: 40) else { return ([], []) }

        var pieces: [Piece] = [], left: [[Int]] = []
        func alternatives(_ face: Int, _ own: Int?) -> [(part: Int, loss: Float)] {
            var totals: [Int: Float] = [:]
            if let own { totals[own] = best.total }
            for p in parts.indices where p != own && scene.fitting[face][p] {
                var top = -Float.infinity
                for k in byFace[face].filter({ options[$0].part == p }).prefix(3) { if let r = search.run(first: .part(k), width: 8) { top = max(top, r.total) } }
                if let r = search.run(first: .free(face, p), width: 8) { top = max(top, r.total) }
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
                pieces.append(Piece(faces: mine.map { scene.faces[$0].face }, ranking: alternatives(main, o.part), isExplained: true, area: mine.reduce(0) { $0 + scene.faces[$1].area }, fit: o.score))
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
        let s = store.stencils(of: parts[o.part].entry, mirrored: scene.mirrored, zoom: scene.zoom)[o.view]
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

        struct State { var used = SIMD4<UInt64>(repeating: 0), left: [Int16], total: Float = 0, picks: [Pick] = [], freeFaces: [Int: [Int]] = [:] }

        func bit(_ f: Int) -> SIMD4<UInt64> { var v = SIMD4<UInt64>(repeating: 0); v[f >> 6] = 1 << UInt64(f & 63); return v }
        func has(_ s: SIMD4<UInt64>, _ f: Int) -> Bool { s[f >> 6] >> UInt64(f & 63) & 1 == 1 }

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
                for m in mine { t.used |= bit(m) }
                t.freeFaces[f] = mine
                return mine.reduce(0) { $0 + scene.faces[$1].area }
            }
            switch p {
            case .part(let k):
                let o = options[k]
                guard s.left[o.part] > 0, (o.bits & s.used) == SIMD4(repeating: 0) else { return nil }
                t.used |= o.bits
                t.total += o.score - (Int(s.left[o.part]) > parts[o.part].seen ? 0 : 1)
                t.left[o.part] -= 1
            case .free(let f, let part):
                guard s.left[part] > 0 else { return nil }
                t.total -= unexplained(claim(f, part), part) + (Int(s.left[part]) > parts[part].seen ? 0 : 1.5)
                t.left[part] -= 1
            case .older(let f): t.total -= older(claim(f))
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
                    for p in parts.indices where scene.fitting[f][p] { if let t = apply(s, .free(f, p)), t.total > (free?.total ?? -.infinity) { free = t } }
                    if let free { next.append(free) }
                    if let t = apply(s, .older(f)) { next.append(t) }
                }
                if next.count > width { next.sort { $0.total > $1.total }; next.removeSubrange(width...) }
                beam = next
            }
            return beam.max { $0.total < $1.total }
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
                    guard var q = account(s, at, scene, ok, scene.light[f]) else { continue }
                    q.part = p; q.view = v
                    q.score -= s.rarity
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
    private static func count(_ samples: UnsafeBufferPointer<Stencil.Sample>, _ at: SIMD2<Int32>, _ scene: Scene, _ ok: UnsafeBufferPointer<Bool>, _ low: SIMD8<Int32>, _ high: SIMD8<Int32>, _ visit: ((Int, Bool, UInt8, UInt32) -> Void)? = nil) -> Count {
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
            if what == Scene.What.cap { agrees = p.kind >= PartView.Kind.cap }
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
    private func account(_ s: Stencil, _ at: SIMD2<Int32>, _ scene: Scene, _ ok: [Bool], _ light: Float) -> Placement? {
        let mirrored = scene.mirrored
        var low = SIMD8<Int32>(repeating: 0), high = SIMD8<Int32>(repeating: 255)
        if light > 0 { for (kind, f) in [(1, Float(1)), (2, mirrored ? 0.956 : 0.925), (3, mirrored ? 1.018 : 1.035)] { let e = light * f, d = max(4, e * 0.034); low[kind] = Int32(e - d); high[kind] = Int32(e + d + 0.5) } }
        var agree = [Int: Int32](), disagree = [Int: Int32](), studless = [Int: Int32](), stray = [Int: Int32]()
        let c = ok.withUnsafeBufferPointer { ok in s.samples.withUnsafeBufferPointer { samples in
            Self.count(samples, at, scene, ok, low, high) { face, agrees, kind, what in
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
        let total = Float(c.good + c.conflict + c.hidden), visible = Float(seen) / max(1, total)
        // Studs cannot come or go: one that the part has but the drawing does not show on the same surface, or the other way round.
        let perStud = 18 * scene.zoom * scene.zoom, missing = Float(mine.reduce(0) { $0 + (studless[$1] ?? 0) }) / perStud, extra = Float(groups.reduce(0) { $0 + (stray[$1] ?? 0) }) / perStud
        let studs = min(6, 1.3 * missing) + min(5, extra)
        // Paper cannot hide anything; other pieces can.
        var score = -Float(c.paper) * 4 / 25 - Self.covering(visible) - spill * 4 / 60 - studs
        if score > -9, !s.room.isEmpty { score -= lineCost(s, at, scene, mine) }
        return Placement(part: 0, score: score, faces: mine, bits: bits, x: Int(at.x), y: Int(at.y), view: 0, visible: visible)
    }
}
