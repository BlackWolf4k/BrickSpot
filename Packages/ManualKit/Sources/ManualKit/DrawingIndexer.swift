import Foundation
import simd

/// What is known about one piece that the step of a drawing adds.
struct PieceRecord: Sendable {
    /// Catalogue entries this could be, best first.
    var candidates: [Int]
    var isCertain: Bool
    /// The same number means the same physical piece, seen again in a later drawing.
    var origin: Int
    /// The step whose parts box it comes from.
    var step: Int
    /// Added in the step of this drawing rather than carried over.
    var isNew: Bool
    var basis: Basis
    /// Where exactly the part lies in this drawing.
    var pose: SceneSolver.Pose?
}

/// What it rests on that a piece is taken for a part.
enum Basis: String, Sendable {
    /// No other part of the step has this colour.
    case color
    /// The outline of the part explains the piece.
    case outline
    /// No outline fits, so the piece got a part that the others left over.
    case leftover
}

/// The parts of a drawing that are still needed once its pixels are gone.
struct DrawingInfo: Sendable {
    let page: Int, step: Int, part: Int
    let rect: CGRect
    let width: Int, height: Int
    let isCallout: Bool
}

/// A finished drawing: which piece every pixel belongs to.
struct IndexedDrawing: Sendable {
    let drawing: DrawingInfo
    /// Piece per pixel, -1 for paper and for everything that was built before this step.
    let pieceOfPixel: [Int16]
    /// The pieces that come from the parts box of this step.
    let pieces: [PieceRecord]
    /// What can be seen of each piece, as closed lines in pixels.
    let outlines: [[[SIMD2<Float>]]]
    /// Whether the outline is that of the part's true shape.
    let isExact: [Bool]
}

/// A drawing taken apart into faces and pieces.
struct DrawingAnalysis: @unchecked Sendable {
    let drawing: Drawing
    let faces: FaceMap, map: InkMap, graph: FaceGraph, groups: PieceGroups
    /// The lines, ready for laying parts over them.
    let plate: FitPlate
    /// How much larger than usual the model is drawn, if its studs tell.
    let zoom: Float?

    init(_ d: Drawing, scale: Float) {
        drawing = d
        faces = FaceSegmenter.segment(d.bitmap, background: d.background)
        map = InkMap(d.bitmap, faces: faces)
        graph = FaceGraph(faces: faces, map: map)
        groups = PieceGrouper.group(faces: faces, map: map, graph: graph, scale: scale)
        let lines = LineMap(d.bitmap, overlay: map.overlay)
        plate = FitPlate(lines, camera: DrawingCamera(drawing: groups.camera.mirrored, lines: lines))
        zoom = plate.camera.zoom(studs: Self.studs(faces, groups))
    }
}

extension DrawingAnalysis {
    /// The middles of the tops of upright studs.
    private static func studs(_ faces: FaceMap, _ groups: PieceGroups) -> [SIMD2<Float>] {
        let some = faces.faces.indices.filter { groups.isStud[$0] == .top && faces.faces[$0].area > 40 }
        guard some.count > 2 else { return [] }
        var number = [Int](repeating: -1, count: faces.faces.count), sum = [SIMD3<Float>](repeating: .zero, count: some.count)
        for (k, f) in some.enumerated() { number[f] = k }
        for (i, f) in faces.labels.enumerated() where f > 0 { let k = number[Int(f) - 1]; if k >= 0 { sum[k] += SIMD3(Float(i % faces.width) + 0.5, Float(i / faces.width) + 0.5, 1) } }
        return sum.map { SIMD2($0.x, $0.y) / $0.z }
    }
}

/// Everything there is to say about a drawing once it is done.
struct DrawingReport {
    let number: Int, indexed: IndexedDrawing, analysis: DrawingAnalysis, facts: [PieceFacts], earlier: EarlierDrawing, hasBase: Bool, isNew: [Bool]
}

/// Finds the pieces that every step adds, and works out which part of its parts box each of them is.
final class DrawingIndexer {
    private let chooser: PartChooser
    private let solver: SceneSolver
    private let scale: Float

    init(chooser: PartChooser, solver: SceneSolver, scale: Float) {
        self.chooser = chooser
        self.solver = solver
        self.scale = scale
    }

    /// How a drawing continues earlier ones.
    private struct Course: Sendable {
        /// The drawing that this one continues, followed by those of its parts that have moved to their place since.
        var base: [Link] = []
        /// Other drawings that may show some of the same pieces.
        var others: [Link] = []
        /// Per face, whether it was added in this drawing.
        var isNew: [Bool] = []
    }

    /// A drawing whose new pieces are identified, but whose old ones still wait for the drawings before it.
    private struct Draft: Sendable {
        /// Finished sub-builds that are attached in this drawing: for every copy, where its parts are.
        var attached: [[Link]] = []
        /// Piece of every face, and what is known about every piece.
        var pieceOfFace: [Int], facts: [PieceFacts], choices: [PartChooser.Choice?], poses: [SceneSolver.Pose?]
    }

    /// Lets diagnostics look at what the solver is asked; called from several threads.
    nonisolated(unsafe) static var probe: (@Sendable (Drawing, Scene, [SceneSolver.Wanted]) -> Void)?

    private var kept: Continuity.Store = [:]
    /// Drawings that no later drawing continues: the finished state of the model and of every sub-build.
    private var open = Set<Int>()
    private var nextOrigin = 0

    /// `drawings` must be in building order. Results are handed over one by one, in order. Stops when the surrounding task is cancelled.
    func run(_ drawings: [Drawing], result: (DrawingReport) -> Void) throws {
        let chunk = 40, window = 7
        var start = 0
        while start < drawings.count {
            try Task.checkCancellation()
            // The drawings of one step belong together.
            var end = min(drawings.count, start + chunk)
            while end < drawings.count, drawings[end].step == drawings[end - 1].step { end += 1 }
            let range = start..<end
            let analyses: [(DrawingAnalysis, EarlierDrawing)] = Parallel.map(range.count) { [scale] in let a = DrawingAnalysis(drawings[range.lowerBound + $0], scale: scale); return (a, EarlierDrawing(a)) }
            for (k, a) in analyses.enumerated() { kept[range.lowerBound + k] = a.1 }

            // Most drawings simply continue one of the few before them.
            let ready = kept
            let near: [[Link]] = Parallel.map(range.count) { k in
                let i = range.lowerBound + k
                var links: [Link] = []
                for j in (max(0, i - window)..<i).reversed() {
                    guard let l = Continuity.link(j, i, ready) else { continue }
                    links.append(l)
                    if l.explained > 0.9 { break }
                }
                return links.sorted { $0.explained > $1.explained }
            }
            var finished: [[Int]] = []
            for (k, links) in near.enumerated() {
                finished.append(open.sorted(by: >))
                if let best = links.first, best.explained > 0.3, best.lines > 0.4 { open.remove(best.from) }
                open.insert(range.lowerBound + k)
            }
            let ended = finished
            let courses: [Course] = Parallel.map(range.count) { k in
                let i = range.lowerBound + k, (a, now) = analyses[k]
                var links = near[k]
                if !a.drawing.isCallout, a.drawing.part == 99 {
                    // Some go back to a model that was set aside while a sub-build was made.
                    func isClear(_ l: Link) -> Bool { l.explained > 0.3 && l.lines > 0.5 }
                    if (links.first?.explained ?? 0) < 0.8 || !links.contains(where: isClear) { links += ended[k].filter { $0 < i - window }.compactMap { Continuity.link($0, i, ready) } }
                    if now.plate.coverage > AlignmentPlate.large, !links.contains(where: isClear) {
                        let likely = links.sorted { $0.explained * $0.lines > $1.explained * $1.lines }.map(\.from), recent = Set(ended[k] + Array(max(0, i - window)..<i)).sorted(by: >)
                        let choices = (likely.prefix(3) + recent).filter { ready[$0]!.plate.coverage > AlignmentPlate.large }
                        links += choices.indices.filter { !choices[..<$0].contains(choices[$0]) }.prefix(7).compactMap { Continuity.zoomedLink(choices[$0], i, ready) }
                    }
                    links.sort { $0.explained * $0.lines > $1.explained * $1.lines }
                }
                let (base, isNew) = Continuity.newFaces(a, now.plate, links: links, ready)
                return Course(base: base, others: Array(links.filter { $0.from != base.first?.from }.prefix(4)), isNew: isNew)
            }
            let known = kept, chooser = chooser, solver = solver, scale = scale
            let steps = Dictionary(grouping: analyses.indices) { analyses[$0].0.drawing.step }.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
            let drafts: [[Draft]] = Parallel.map(steps.count) { s in
                // Every part is used once, so what one drawing of a step shows is no longer missing in the next.
                var left = chooser.wanted[analyses[steps[s][0]].0.drawing.step] ?? []
                return steps[s].map { k in
                    let d = Self.draft(analyses[k].0, known[range.lowerBound + k]!, courses[k], finished: ended[k], known, chooser, solver, parts: left, scale: scale)
                    for case let c? in d.choices where c.isCertain { if let n = left.firstIndex(where: { $0.entry == c.candidates[0] }), left[n].seen < left[n].quantity { left[n].seen += 1 } }
                    return d
                }
            }

            for (d, k) in zip(drafts.joined(), steps.joined()).sorted(by: { $0.1 < $1.1 }) {
                let i = range.lowerBound + k, a = analyses[k].0
                if let base = courses[k].base.first { open.remove(base.from) }
                let (pieces, painted) = resolve(a, courses[k], d, zoom: kept[i]!.zoom), pieceOfPixel = painted.pieceOfPixel
                kept[i]!.pieces = pieces
                kept[i]!.pieceOfPixel = pieceOfPixel
                let info = DrawingInfo(page: a.drawing.page, step: a.drawing.step, part: a.drawing.part, rect: a.drawing.rect, width: a.drawing.bitmap.width, height: a.drawing.bitmap.height, isCallout: a.drawing.isCallout)
                result(DrawingReport(number: i, indexed: IndexedDrawing(drawing: info, pieceOfPixel: pieceOfPixel, pieces: pieces, outlines: painted.outlines, isExact: painted.isExact), analysis: a, facts: d.facts, earlier: kept[i]!, hasBase: !courses[k].base.isEmpty, isNew: courses[k].isNew))
            }
            start = range.upperBound
            // Forget what cannot be continued any more: small sub-builds are attached soon, big models can wait long.
            open = open.filter { start - $0 < 30 + (kept[$0]?.plate.coverage ?? 0) / 1200 }
            let recent = open
            kept = kept.filter { $0.key >= start - window || recent.contains($0.key) }
        }
    }

    /// Finds out which parts the new pieces of a drawing are.
    private static func draft(_ a: DrawingAnalysis, _ now: EarlierDrawing, _ c: Course, finished: [Int], _ store: Continuity.Store, _ chooser: PartChooser, _ solver: SceneSolver, parts wanted: [SceneSolver.Wanted], scale: Float) -> Draft {
        let groups = a.groups, facts = PieceFacts.collect(a.faces, groups.groupOfFace, count: groups.count, isNew: c.isNew)
        let attached = Continuity.attachments(a, now, isNew: c.isNew, base: c.base.first?.from, finished, store)
        var d = Draft(attached: attached, pieceOfFace: groups.groupOfFace, facts: facts, choices: [PartChooser.Choice?](repeating: nil, count: groups.count), poses: [SceneSolver.Pose?](repeating: nil, count: groups.count))
        guard !wanted.isEmpty, facts.contains(where: \.isNew) else { return d }

        // Pieces of a sub-build that is attached now were identified while it was made.
        let elsewhere = attached.compactMap { l in store[l[0].from].map { Continuity.agreement(a, $0, l) } }
        let entries = wanted.map(\.entry)
        let (scene, candidates) = chooser.scene(a, facts, entries: entries, zoom: now.zoom, scale: scale) { g in facts[g].isNew && !elsewhere.contains { $0[g] > 0.5 } }
        guard candidates.contains(where: { !$0.isEmpty }) else { return d }
        probe?(a.drawing, scene, wanted)
        let pieces = solver.solve(scene, parts: wanted)

        // Pieces found by the solver replace the groups they are made of.
        var pieceOfFace = groups.groupOfFace, next = groups.count
        for p in pieces {
            for f in p.faces { pieceOfFace[f] = next }
            d.choices.append(chooser.choice(p, entries: entries))
            d.poses.append(p.pose)
            next += 1
        }
        // Stud sides and slivers follow the faces they touch.
        for (f, g) in groups.groupOfFace.enumerated() where pieceOfFace[f] == g && !candidates[g].isEmpty {
            var touching: [Int: Float] = [:]
            for e in a.graph.edges where Int(e.a) == f + 1 || Int(e.b) == f + 1 {
                let o = Int(e.a) == f + 1 ? Int(e.b) : Int(e.a)
                if o > 0, pieceOfFace[o - 1] >= groups.count { touching[pieceOfFace[o - 1], default: 0] += e.plain }
            }
            if let best = touching.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) { pieceOfFace[f] = best.key }
        }
        d.pieceOfFace = pieceOfFace
        d.facts = PieceFacts.collect(a.faces, pieceOfFace, count: next, isNew: c.isNew)
        for g in groups.count..<next { d.facts[g].isNew = true }
        return d
    }

    /// Gives every piece its identity: its own if it is new, otherwise that of the same piece in an earlier drawing of the step.
    private func resolve(_ a: DrawingAnalysis, _ c: Course, _ draft: Draft, zoom: Float) -> (pieces: [PieceRecord], painted: PiecePainter.Result) {
        var d = draft
        let isChanged = split(&d, a, c)
        typealias Votes = (from: Int, votes: [(piece: Int, share: Float)?])
        let step = a.drawing.step
        func votes(_ links: [Link]) -> Votes? {
            links.first.flatMap { l in kept[l.from].map { (l.from, Continuity.votes(a, pieceOfFace: d.pieceOfFace, count: d.facts.count, $0, links)) } }
        }
        /// The earlier piece with the largest share, if that is large enough.
        func best(_ lists: [Votes], _ g: Int, above limit: Float) -> (list: Int, record: PieceRecord)? {
            guard let (k, v) = lists.indices.compactMap({ k in lists[k].votes[g].map { (k, $0) } }).filter({ $0.1.share > limit }).max(by: { $0.1.share < $1.1.share }) else { return nil }
            let r = kept[lists[k].from]!.pieces[v.piece]
            return r.step == step ? (k, r) : nil
        }
        let fromBase = votes(c.base).map { [$0] } ?? [], fromParts = d.attached.compactMap(votes)
        lazy var fromOthers = c.others.compactMap { votes([$0]) }
        // Every further copy of a sub-build consists of pieces of its own.
        var copies: [SIMD2<Int>: Int] = [:]
        func copied(_ r: PieceRecord, of link: Int) -> PieceRecord {
            guard d.attached[..<link].contains(where: { $0[0].from == d.attached[link][0].from }) else { return r }
            var r = r
            let key = SIMD2(link, r.origin)
            if copies[key] == nil { nextOrigin += 1; copies[key] = nextOrigin }
            r.origin = copies[key]!
            return r
        }
        var found: [PieceRecord?] = d.facts.indices.map { g in
            let p = d.facts[g]
            guard p.area >= 10 else { return nil }
            if let c = d.choices[g] { var r = new(c, step: step); r.pose = d.poses[g]; return r }
            if p.isNew, let (link, r) = best(fromParts, g, above: 0.45) { var r = copied(r, of: link); r.isNew = true; r.pose = moved(r, a, d.attached.filter { kept[$0[0].from] != nil }[link]); return r }
            if !p.isNew, let (_, r) = best(fromBase, g, above: 0.35) { var r = r; r.isNew = false; r.pose = moved(r, a, c.base); return r }
            if let (list, r) = best(fromOthers, g, above: 0.55) { var r = r; r.isNew = p.isNew; r.pose = moved(r, a, c.others.filter { $0.from == fromOthers[list].from }); return r }
            return nil
        }
        // Everything else was there before, but it still has a say in where the small bits around it belong.
        let isKnown = d.facts.map { $0.area >= 10 }
        // Fragments with the same origin are one piece.
        var first: [Int: Int] = [:], target = Array(found.indices)
        for (g, r) in found.enumerated() { if let r { if let k = first[r.origin] { target[g] = k; if r.isNew { found[k]!.isNew = true } } else { first[r.origin] = g } } }
        limit(&found, &target, a, d, zoom)
        // What is too small or too dark to say anything, like the side of a stud, belongs to the piece it touches most.
        var touching: [Int: [Int: Float]] = [:]
        for e in a.graph.edges where e.a > 0 {
            let p = d.pieceOfFace[Int(e.a) - 1], q = d.pieceOfFace[Int(e.b) - 1], contact = e.plain + 0.3 * e.red
            if p != q { if !isKnown[p] { touching[p, default: [:]][q, default: 0] += contact }; if !isKnown[q] { touching[q, default: [:]][p, default: 0] += contact } }
        }
        for _ in 0..<3 {
            for (g, around) in touching.sorted(by: { $0.key < $1.key }) where target[g] == g {
                if let best = around.filter({ isKnown[target[$0.key]] }).max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) { target[g] = target[best.key] }
            }
        }
        var number = [Int](repeating: -1, count: found.count), pieces: [PieceRecord] = []
        for g in found.indices where target[g] == g { if let r = found[g] { number[g] = pieces.count; pieces.append(r) } }
        let chooser = chooser, owner = d.pieceOfFace.map { number[target[$0]] }
        // Now that it is known where every piece lies, its shape can be laid over those that were told by other means.
        let late = LateFitter(analysis: a, sights: solver.store.sights, owner: owner, zoom: zoom), known = pieces
        let poses = Parallel.map(pieces.count) { p in known[p].pose ?? late.pose(of: p, entry: known[p].candidates[0]) }
        for p in pieces.indices { pieces[p].pose = poses[p] }
        var painter = PiecePainter(analysis: a, sights: solver.store.sights, owner: owner, poses: poses,
                                   fits: { f, p in !chooser.fitting(a.faces.faces[f].color, among: [pieces[p].candidates[0]]).isEmpty }, isYoung: { f, p in pieces[p].isNew ? c.isNew[f] : isChanged[f] })
        return (pieces, painter.run())
    }

    /// A colour area that joins several pieces of an earlier drawing, or one of them and something older, falls apart into them again.
    /// Also tells which faces look different from before.
    private func split(_ d: inout Draft, _ a: DrawingAnalysis, _ c: Course) -> [Bool] {
        let faces = a.faces.faces, n = faces.count
        guard let l = c.base.first, let earlier = kept[l.from], !earlier.pieces.isEmpty else { return [Bool](repeating: true, count: n) }
        let votes = Continuity.faceVotes(a, earlier, c.base)
        var members: [Int: [Int]] = [:]
        for (f, g) in d.pieceOfFace.enumerated() where d.choices[g] == nil { members[g, default: []].append(f) }
        var next = d.facts.count
        for (_, list) in members.sorted(by: { $0.key < $1.key }) where list.count > 1 {
            var areas: [Int: Int] = [:]
            for f in list where faces[f].area >= 12 && faces[f].color.luma >= InkMap.inkLuma { if let v = votes[f] { areas[v, default: 0] += faces[f].area } }
            let parts = areas.filter { $0.value >= 20 }.sorted { ($0.value, $0.key) > ($1.value, $1.key) }
            guard parts.count > 1 else { continue }
            // Faces that say nothing stay with the largest.
            for part in parts.dropFirst() {
                for f in list where votes[f] == part.key { d.pieceOfFace[f] = next }
                d.choices.append(nil); d.poses.append(nil)
                next += 1
            }
        }
        if next > d.facts.count {
            let isNew = d.facts.map(\.isNew)
            d.facts = PieceFacts.collect(a.faces, d.pieceOfFace, count: next, isNew: c.isNew)
            for g in isNew.indices where d.choices[g] != nil { d.facts[g].isNew = isNew[g] }
        }
        return votes.map { $0 == nil }
    }

    /// Where a piece of an earlier drawing lies now.
    private func moved(_ r: PieceRecord, _ a: DrawingAnalysis, _ links: [Link]) -> SceneSolver.Pose? {
        guard let pose = r.pose else { return nil }
        let mirrored = a.groups.camera.mirrored
        var best: (fit: FitPlate.Fit, value: Float)?
        for l in links where kept[l.from]?.mirrored == mirrored {
            let sight = solver.store.sights.sights(of: pose.entry, mirrored: mirrored)[pose.fit.sight], old = pose.fit.at
            let t = l.alignment.target(Int(old.x), Int(old.y)), at = SIMD2(Float(t.x), Float(t.y)) + (old - old.rounded(.down)), zoom = pose.fit.zoom * l.alignment.zoom
            var f = a.plate.refined(.init(sight: pose.fit.sight, at: at, zoom: zoom, score: 0), sight, usual: zoom, slack: 0.012)
            // With little of it in view, where the drawing as a whole has moved to is more reliable.
            if f.share < 0.3 || simd_distance(f.at, at) > 4 { let share = f.share; f = .init(sight: pose.fit.sight, at: at, zoom: zoom); f.share = min(share, 0.3) }
            if f.share > best?.value ?? -1 { best = (f, f.share) }
        }
        return best.map { SceneSolver.Pose(entry: pose.entry, fit: $0.fit, stencil: pose.stencil) }
    }

    /// No step shows more pieces than its parts box holds. What is too many is a bit of one of the others, another part that is still
    /// missing, or something older after all.
    private func limit(_ found: inout [PieceRecord?], _ target: inout [Int], _ a: DrawingAnalysis, _ d: Draft, _ zoom: Float) {
        guard let wanted = chooser.wanted[a.drawing.step] else { return }
        var boxes: [Int: PixelRect] = [:], areas: [Int: Float] = [:]
        for (f, face) in a.faces.faces.enumerated() where found[d.pieceOfFace[f]] != nil {
            let g = target[d.pieceOfFace[f]]
            boxes[g] = boxes[g].map { $0.union(face.bounds) } ?? face.bounds
            areas[g, default: 0] += Float(face.area)
        }
        var shown: [Int: [Int]] = [:]
        for g in found.indices where target[g] == g { if let r = found[g] { shown[r.candidates[0], default: []].append(g) } }
        var room = Dictionary(wanted.map { ($0.entry, $0.quantity) }, uniquingKeysWith: +)
        for (entry, list) in shown { room[entry, default: 0] -= list.count }
        for w in wanted {
            guard let all = shown[w.entry], all.count > w.quantity else { continue }
            let order = all.sorted { (found[$0]!.isCertain ? 1 : 0, areas[$0] ?? 0) > (found[$1]!.isCertain ? 1 : 0, areas[$1] ?? 0) }
            let sizes = solver.store.stencils(of: w.entry, mirrored: a.groups.camera.mirrored, zoom: zoom).map { ($0.boxes[0].box.width + 3, $0.boxes[0].box.height + 3) }
            let mine = Array(order.prefix(w.quantity))
            for g in order.dropFirst(w.quantity) {
                guard let box = boxes[g] else { continue }
                // The bit may peep out on the other side of something that covers the middle.
                let hosts = mine.compactMap { k -> (Int, Int)? in
                    guard let b = boxes[k] else { return nil }
                    let u = b.union(box)
                    return sizes.contains { u.width <= $0.0 && u.height <= $0.1 } ? (k, b.gap(to: box)) : nil
                }
                if let host = hosts.min(by: { ($0.1, $0.0) < ($1.1, $1.0) })?.0 {
                    target[g] = host
                    boxes[host] = boxes[host]!.union(box)
                    areas[host, default: 0] += areas[g] ?? 0
                } else if let next = found[g]!.candidates.dropFirst().first(where: { (room[$0] ?? 0) > 0 }) {
                    room[next]! -= 1
                    found[g]!.candidates = [next] + found[g]!.candidates.filter { $0 != next }
                    found[g]!.isCertain = false
                } else { found[g] = nil }
                room[w.entry]! += 1
            }
        }
        // Whatever was merged into a piece that moved on follows it.
        for g in target.indices { var t = target[g]; while target[t] != t { t = target[t] }; target[g] = t }
    }

    private func new(_ c: PartChooser.Choice, step: Int) -> PieceRecord {
        nextOrigin += 1
        return PieceRecord(candidates: c.candidates, isCertain: c.isCertain, origin: nextOrigin, step: step, isNew: true, basis: c.basis)
    }
}

/// What can be measured of one piece in a drawing.
struct PieceFacts: Sendable {
    var area: Float = 0
    var color = RGB(0, 0, 0)
    var isNew = false

    static func collect(_ faces: FaceMap, _ pieceOfFace: [Int], count: Int, isNew: [Bool]) -> [PieceFacts] {
        var out = [PieceFacts](repeating: PieceFacts(), count: count)
        var added = [Float](repeating: 0, count: count), largest = [Int](repeating: 0, count: count)
        for (i, f) in faces.faces.enumerated() where f.color.luma >= InkMap.inkLuma {
            let g = pieceOfFace[i]
            out[g].area += Float(f.area)
            if isNew[i] { added[g] += Float(f.area) }
            if f.area > largest[g] { largest[g] = f.area; out[g].color = f.color }
        }
        for g in out.indices { out[g].isNew = added[g] > 0.5 * out[g].area }
        return out
    }
}
