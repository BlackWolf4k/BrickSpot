import Foundation

/// Which faces of a drawing touch, and whether the line between them is ordinary ink or the red outline of a new piece.
struct FaceGraph: Sendable {
    struct Edge: Sendable {
        var a: Int32, b: Int32
        /// Length of the shared border, by the kind of line on it.
        var red: Float = 0, plain: Float = 0
        /// How often one face lies directly above or to the left of the other.
        var aAbove: Float = 0, bAbove: Float = 0, aLeft: Float = 0, bLeft: Float = 0
    }

    /// How many pixels of ink the faces take before the paper gets any.
    private static let headStart = 4

    let edges: [Edge]
    /// Closest face of every pixel, so ink belongs to a face too; 0 is background.
    let nearest: [Int32]

    init(faces: FaceMap, map: InkMap) {
        let w = faces.width, h = faces.height, n = w * h
        var nearest = faces.labels
        // Grow all faces into the ink one pixel at a time; they meet in the middle of each line.
        var ring: [Int32] = [], queued = [Bool](repeating: false, count: n)
        for i in 0..<n where nearest[i] == FaceMap.ink {
            let x = i % w, y = i / w
            if (x > 0 && nearest[i - 1] >= 0) || (x < w - 1 && nearest[i + 1] >= 0) || (y > 0 && nearest[i - w] >= 0) || (y < h - 1 && nearest[i + w] >= 0) { ring.append(Int32(i)); queued[i] = true }
        }
        // The outline of the model belongs to the model, so paper has to wait a little. The red line around it is printed on the paper.
        var owners: [Int32] = [], round = 0
        while !ring.isEmpty {
            owners.removeAll(keepingCapacity: true)
            round += 1
            for r in ring {
                let i = Int(r), x = i % w, y = i / w
                // Prefer a real face over background, so outlines count as part of the model.
                var owner: Int32 = -1
                if x > 0 { owner = max(owner, nearest[i - 1]) }
                if x < w - 1 { owner = max(owner, nearest[i + 1]) }
                if y > 0 { owner = max(owner, nearest[i - w]) }
                if y < h - 1 { owner = max(owner, nearest[i + w]) }
                owners.append(owner == 0 && round <= Self.headStart && !map.overlay[i] ? -1 : owner)
            }
            var next: [Int32] = []
            for (r, owner) in zip(ring, owners) { nearest[Int(r)] = owner }
            for (r, owner) in zip(ring, owners) {
                guard owner >= 0 else { next.append(r); continue }
                let i = Int(r), x = i % w, y = i / w
                func reach(_ j: Int) { if nearest[j] == FaceMap.ink, !queued[j] { queued[j] = true; next.append(Int32(j)) } }
                if x > 0 { reach(i - 1) }
                if x < w - 1 { reach(i + 1) }
                if y > 0 { reach(i - w) }
                if y < h - 1 { reach(i + w) }
            }
            ring = next
        }
        self.nearest = nearest

        var table: [UInt64: Edge] = [:]
        func isRed(_ i: Int) -> Bool {
            let x = i % w, y = i / w
            for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where map.stroke[yy * w + xx] { return true } }
            return false
        }
        func meet(_ i: Int, _ j: Int, vertical: Bool) {
            let p = nearest[i], q = nearest[j]
            guard p != q, p >= 0, q >= 0 else { return }
            let red = isRed(i) || isRed(j)
            table[UInt64(UInt32(min(p, q))) << 32 | UInt64(UInt32(max(p, q))), default: Edge(a: min(p, q), b: max(p, q))].count(red: red, vertical: vertical, aFirst: p < q)
        }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            if x < w - 1 { meet(i, i + 1, vertical: false) }
            if y < h - 1 { meet(i, i + w, vertical: true) }
        } }
        edges = table.values.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
    }
}

private extension FaceGraph.Edge {
    mutating func count(red isRed: Bool, vertical: Bool, aFirst: Bool) {
        if isRed { red += 1 } else { plain += 1 }
        switch (vertical, aFirst) {
        case (true, true): aAbove += 1
        case (true, false): bAbove += 1
        case (false, true): aLeft += 1
        case (false, false): bLeft += 1
        }
    }
}

/// Decides which faces belong to the pieces added in this step.
enum NewFaces {
    /// `evidence[i]` is positive when face i (0-based) looks added and negative when it was already there; the size is the confidence in pixels.
    /// `lines` tells for every edge of the graph whether its line was there before, `enclosed` how much of every face lies inside a closed red outline.
    static func solve(faces: FaceMap, graph: FaceGraph, evidence: [Float], lines: [LineCheck] = [], hasOutline: Bool, enclosed: [Float] = []) -> [Bool] {
        let n = faces.faces.count + 1
        let redWeight: Float = 3
        struct Rule { var a: Int, b: Int, differ: Bool, weight: Float }
        var rules: [Rule] = []
        for e in graph.edges {
            // Between two pieces the line can be hidden, because it is drawn behind whatever is in front. Paper is always
            // at the back, so there a missing red line proves that a piece is old.
            let plainWeight: Float = e.a == 0 && hasOutline ? 2.5 : 0.6
            if e.red * redWeight > e.plain * plainWeight { if e.red >= 3 { rules.append(Rule(a: Int(e.a), b: Int(e.b), differ: true, weight: e.red * redWeight - e.plain * plainWeight)) } }
            else { rules.append(Rule(a: Int(e.a), b: Int(e.b), differ: false, weight: e.plain * plainWeight - e.red * redWeight)) }
        }
        // With an outline, looking different is only a hint: the model may have grown in drawings that show it from another side.
        for (i, v) in evidence.enumerated() where v != 0 { rules.append(Rule(a: 0, b: i + 1, differ: v > 0, weight: v > 0 && hasOutline ? 0.25 * v : abs(v))) }
        // What a closed line goes around is new beyond doubt. The opposite is not certain, because lines can be hidden in places.
        for (i, v) in enclosed.enumerated() where v > 0.8 && faces.faces[i].area >= 6 { rules.append(Rule(a: 0, b: i + 1, differ: true, weight: 1000 + Float(faces.faces[i].area))) }
        rules.sort { $0.weight > $1.weight }

        // Strongest rules first, keeping only those that do not contradict earlier ones.
        var parent = Array(0..<n), flip = [Bool](repeating: false, count: n)
        func root(_ i: Int) -> (Int, Bool) {
            var r = i, odd = false
            while parent[r] != r { odd = odd != flip[r]; r = parent[r] }
            var c = i, o = odd
            while parent[c] != r, c != r { let next = parent[c], f = flip[c]; parent[c] = r; flip[c] = o; o = o != f; c = next }
            return (r, odd)
        }
        for r in rules {
            let (p, x) = root(r.a), (q, y) = root(r.b)
            if p != q { parent[p] = q; flip[p] = (x != y) != r.differ }
        }
        let base = root(0)
        var isNew = (0..<n).map { i -> Bool in let r = root(i); return r.0 == base.0 && r.1 != base.1 }

        // Then let every face reconsider given all of its neighbours.
        var around = [[(Int, Float)]](repeating: [], count: n)
        for r in rules { let v = r.differ ? r.weight : -r.weight; around[r.a].append((r.b, v)); around[r.b].append((r.a, v)) }
        // A line that was not there before belongs to something new on at least one of its sides.
        var fresh = [[(Int, Float)]](repeating: [], count: n)
        for (e, l) in zip(graph.edges, lines) {
            let v = Self.freshWeight * max(0, l.fresh - 0.5 * l.kept)
            guard v > 3 else { continue }
            fresh[Int(e.a)].append((Int(e.b), v)); fresh[Int(e.b)].append((Int(e.a), v))
        }
        for _ in 0..<12 {
            var changed = false
            for i in 1..<n {
                // Positive pull means "unlike the neighbour".
                var pull: Float = 0
                for (j, v) in around[i] { pull += isNew[j] ? -v : v }
                for (j, v) in fresh[i] where !isNew[j] { pull += v }
                let want = pull > 0
                if want != isNew[i], abs(pull) > 0.01 { isNew[i] = want; changed = true }
            }
            if !changed { break }
        }
        if hasOutline { removeUnmarked(&isNew, graph) }
        return Array(isNew.dropFirst())
    }

    /// Groups of faces that have no red line around them are not new after all.
    private static func removeUnmarked(_ isNew: inout [Bool], _ graph: FaceGraph) {
        var parent = Array(isNew.indices)
        func root(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        for e in graph.edges where e.a > 0 && isNew[Int(e.a)] && isNew[Int(e.b)] && e.plain >= e.red { parent[root(Int(e.a))] = root(Int(e.b)) }
        var red = [Float](repeating: 0, count: isNew.count), plain = red
        for e in graph.edges {
            for (i, j) in [(Int(e.a), Int(e.b)), (Int(e.b), Int(e.a))] where i > 0 && isNew[i] && !isNew[j] { red[root(i)] += e.red; plain[root(i)] += e.plain }
        }
        for i in 1..<isNew.count where isNew[i] { let r = root(i); if red[r] < 6 || red[r] < 0.1 * plain[r] { isNew[i] = false } }
    }

    /// How much of a face looks the same as in the aligned earlier drawing.
    struct Comparison: Sendable {
        var same: Float = 0, other: Float = 0

        /// Positive when the face looks added, negative when it was already there; the size is the confidence in pixels.
        var evidence: Float {
            let total = same + other
            guard total > 3 else { return 0 }
            // Half-changed faces are typical for a new piece in the colour of what is below it.
            let share = same / total
            return (share > 0.86 ? -(share - 0.7) / 0.3 : (0.86 - share) / 0.86) * total.squareRoot() * 4
        }
    }

    /// How far a colour may be off to count as unchanged, before allowing for its brightness.
    private static let tolerance = 8
    /// What a pixel of a new line counts, compared with other signs that something is new.
    private static let freshWeight: Float = 1.5

    /// How much of the line between two faces an earlier drawing shows at the same place, in pixels.
    struct LineCheck: Sendable { var kept: Float = 0, fresh: Float = 0 }

    /// Checks for every edge of the graph whether its line was there before, in any of the `earlier` pictures.
    static func lines(faces: FaceMap, graph: FaceGraph, map: InkMap, earlier: [(plate: AlignmentPlate, overlay: [Bool], alignment: Alignment)]) -> [LineCheck] {
        let w = faces.width, h = faces.height, near = graph.nearest
        var number: [UInt64: Int] = [:]
        for (k, e) in graph.edges.enumerated() { number[UInt64(UInt32(e.a)) << 32 | UInt64(UInt32(e.b))] = k }
        var out = [LineCheck](repeating: LineCheck(), count: graph.edges.count)
        func check(_ x: Int, _ y: Int, _ p: Int32, _ q: Int32) {
            guard let k = number[UInt64(UInt32(min(p, q))) << 32 | UInt64(UInt32(max(p, q)))] else { return }
            let a = p > 0 ? faces.faces[Int(p) - 1].color : nil, b = q > 0 ? faces.faces[Int(q) - 1].color : nil
            // The middle of the line stands out most.
            var best = 0, at = (x, y)
            for yy in max(0, y - 2)...min(h - 1, y + 2) { for xx in max(0, x - 2)...min(w - 1, x + 2) {
                let i = yy * w + xx
                if map.overlay[i] { return }
                guard faces.labels[i] == FaceMap.ink else { continue }
                let c = map.colors[i], d = min(a.map { c.distance(to: $0) } ?? .max, b.map { c.distance(to: $0) } ?? .max)
                if d > best { best = d; at = (xx, yy) }
            } }
            guard best >= 60 else { return }
            let color = map.colors[at.1 * w + at.0]
            var isKnown = false
            for (n, e) in earlier.enumerated() {
                let (qx, qy) = e.alignment.source(at.0, at.1), ew = e.plate.width, eh = e.plate.height
                guard qx >= 0, qy >= 0, qx < ew, qy < eh else { if n == 0, map.hasOutline { return }; if n == 0 { isKnown = true }; continue }
                isKnown = true
                for yy in max(0, qy - 1)...min(eh - 1, qy + 1) { for xx in max(0, qx - 1)...min(ew - 1, qx + 1) {
                    let j = yy * ew + xx
                    if e.overlay[j] { return }
                    if e.plate.pixels[j].distance(to: color) * 2 <= best { out[k].kept += 1; return }
                } }
            }
            if isKnown { out[k].fresh += 1 }
        }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, p = near[i]
            guard p >= 0 else { continue }
            if x < w - 1, near[i + 1] >= 0, near[i + 1] != p { check(x, y, p, near[i + 1]) }
            if y < h - 1, near[i + w] >= 0, near[i + w] != p { check(x, y, p, near[i + w]) }
        } }
        return out
    }

    /// Pixels that look different from an earlier picture at the same place.
    static func changes(faces: FaceMap, map: InkMap, earlier: AlignmentPlate, alignment: Alignment) -> [Bool] {
        let w = faces.width, h = faces.height
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            guard faces.labels[i] != FaceMap.background, !map.overlay[i] else { continue }
            let (qx, qy) = alignment.source(x, y)
            var best = Int.max
            for yy in (qy - 1)...(qy + 1) { for xx in (qx - 1)...(qx + 1) where xx >= 0 && yy >= 0 && xx < earlier.width && yy < earlier.height {
                best = min(best, earlier.pixels[yy * earlier.width + xx].distance(to: map.colors[i]))
            } }
            out[i] = best > 36
        } }
        return out
    }

    /// Compares every face with what was at the same place before, in any of the `earlier` pictures.
    static func compare(faces: FaceMap, map: InkMap, earlier: [(plate: AlignmentPlate, overlay: [Bool], alignment: Alignment)]) -> [Comparison] {
        let w = faces.width, h = faces.height
        enum State: UInt8 { case missing, found, unknown }
        var states = [State](repeating: .missing, count: w * h)
        for (k, e) in earlier.enumerated() {
            let pixels = e.plate.pixels, hidden = e.overlay, alignment = e.alignment, ew = e.plate.width, eh = e.plate.height
            // Beyond the edge of the earlier picture, which the page may have cut off, nothing is known.
            let isCut = k == 0 && map.hasOutline
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                guard faces.labels[i] > 0, !map.overlay[i], states[i] != .found else { continue }
                let (qx, qy) = alignment.source(x, y), color = map.colors[i]
                // Unchanged surfaces hardly ever differ by more, and the sides of dark pieces do not differ by much more.
                let limit = Self.tolerance + color.luma / 16
                if isCut, qx < 0 || qy < 0 || qx >= ew || qy >= eh { states[i] = .unknown }
                search: for yy in max(0, qy - 1)..<max(0, qy - 1, min(eh, qy + 2)) { for xx in max(0, qx - 1)..<max(0, qx - 1, min(ew, qx + 2)) {
                    let j = yy * ew + xx
                    if hidden[j] { states[i] = .unknown }
                    if pixels[j].distance(to: color) <= limit { states[i] = .found; break search }
                } }
            } }
        }
        var out = [Comparison](repeating: Comparison(), count: faces.faces.count)
        for (i, f) in faces.labels.enumerated() where f > 0 && !map.overlay[i] {
            switch states[i] {
            case .found: out[Int(f) - 1].same += 1
            case .missing: out[Int(f) - 1].other += 1
            case .unknown: break
            }
        }
        return out
    }
}
