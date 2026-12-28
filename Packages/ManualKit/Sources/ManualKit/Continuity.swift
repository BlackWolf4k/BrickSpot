import Foundation

/// What later drawings need to know about an earlier one.
struct EarlierDrawing: Sendable {
    let plate: AlignmentPlate
    /// Red outlines and arrows, which hide what is behind them.
    let overlay: [Bool]
    /// The separate parts of the drawing, largest first, when there is more than one.
    let islands: [AlignmentPlate]
    /// The model as a whole at the end of a step, rather than a sub-build on the side.
    let isMain: Bool
    let step: Int
    /// Seen from the other side.
    let mirrored: Bool
    /// How much larger than usual the model is drawn; without studs to go by it is the usual size, which nearly all drawings have.
    let zoom: Float
    /// Piece per pixel, as an index into `pieces`; -1 is paper and whatever was built before its step.
    var pieceOfPixel: [Int16] = []
    var pieces: [PieceRecord] = []

    init(_ a: DrawingAnalysis) {
        plate = AlignmentPlate(a.drawing.bitmap, faces: a.faces, map: a.map, background: a.drawing.background)
        overlay = a.map.overlay
        isMain = a.drawing.part == 99 && !a.drawing.isCallout
        step = a.drawing.step
        mirrored = a.groups.camera.mirrored
        zoom = a.zoom ?? 1
        let found = Islands(faces: a.faces, map: a.map, graph: a.graph)
        islands = found.areas.count < 2 ? [] : found.areas.indices.prefix(8).map { AlignmentPlate(a.drawing.bitmap, faces: a.faces, map: a.map, background: a.drawing.background, island: (found, $0)) }
    }

    func plate(_ island: Int?) -> AlignmentPlate { island.map { islands[$0] } ?? plate }
}

/// Where an earlier drawing, or a separate part of it, is found in a later one.
struct Link: Sendable {
    var from: Int
    /// The part of the earlier drawing that moved; nil means the drawing as a whole.
    var island: Int?
    var alignment: Alignment
    /// Share of the earlier drawing's lines that are still there.
    var lines: Float = 0
    /// Share of the later drawing that this accounts for.
    var explained: Float = 0
}

/// Follows the model from drawing to drawing.
enum Continuity {
    typealias Store = [Int: EarlierDrawing]

    /// Looks for an earlier drawing in a later one: as a whole, by its largest part, or drawn at another size.
    static func link(_ earlier: Int, _ later: Int, _ store: Store) -> Link? {
        guard let p = store[earlier], let c = store[later] else { return nil }
        var best: Link?
        func consider(_ plate: AlignmentPlate, _ island: Int?, _ a: Alignment) {
            let l = Link(from: earlier, island: island, alignment: a, lines: lineShare(plate, c.plate, a), explained: a.score * Float(plate.coverage) / Float(max(1, c.plate.coverage)))
            if l.lines * l.explained > (best.map { $0.lines * $0.explained } ?? 0) { best = l }
        }
        func attempt(_ plate: AlignmentPlate, _ island: Int?) {
            guard Float(plate.coverage) > 0.05 * Float(c.plate.coverage), plate.coverage < 3 * c.plate.coverage, let a = Aligner.align(plate, in: c.plate), a.score > 0.36 else { return }
            consider(plate, island, a)
        }
        attempt(p.plate, nil)
        for (k, i) in p.islands.enumerated() where (best?.alignment.score ?? 0) < 0.6 && i.coverage * 5 > p.plate.coverage { attempt(i, k) }
        return best
    }

    /// Looks again for large drawings that nothing fits so far, allowing for another size and some perspective.
    static func zoomedLink(_ earlier: Int, _ later: Int, _ store: Store) -> Link? {
        guard let p = store[earlier], let c = store[later], p.plate.coverage > AlignmentPlate.large, c.plate.coverage > AlignmentPlate.large, let a = Aligner.alignZoomed(p.plate, in: c.plate) else { return nil }
        let lines = lineShare(p.plate, c.plate, a)
        guard lines > 0.3 else { return nil }
        return Link(from: earlier, alignment: a, lines: lines, explained: lines * Float(p.plate.coverage) / Float(c.plate.coverage))
    }

    /// Share of the line points of an earlier drawing that fall on such a line again, among those that are not hidden by new pieces.
    private static func lineShare(_ earlier: AlignmentPlate, _ later: AlignmentPlate, _ a: Alignment, isHidden: ((Int) -> Bool)? = nil) -> Float {
        var hits = 0, tries = 0
        for p in earlier.manyCores.isEmpty ? earlier.cores : earlier.manyCores {
            let t = a.target(Int(p.x), Int(p.y))
            guard t.x >= 0, t.y >= 0, t.x < later.width, t.y < later.height else { continue }
            let i = t.y * later.width + t.x
            if isHidden?(i) == true { continue }
            tries += 1
            if later.pixels[i].distance(to: p.color) <= 90 { hits += 1 }
        }
        return tries < 12 ? 0 : Float(hits) / Float(tries)
    }

    /// Follows the floating parts of the earlier drawing to the places where they are attached now.
    private static func followed(_ a: DrawingAnalysis, _ later: AlignmentPlate, _ l: Link, _ p: EarlierDrawing) -> [Link] {
        guard p.islands.count > 1 else { return [l] }
        // Only what is not explained by the drawing as a whole can be a part that has arrived.
        let changed = NewFaces.changes(faces: a.faces, map: a.map, earlier: p.plate, alignment: l.alignment)
        var links = [l]
        for (k, part) in p.islands.enumerated() where k != l.island {
            guard let now = Aligner.follow(part, from: l.alignment.offset, in: later, changed: changed, zoom: l.alignment.zoom) else { continue }
            links.append(Link(from: l.from, island: k, alignment: now))
        }
        return links
    }

    /// Picks the drawing this one continues, together with the parts of it that have moved, and marks the faces that were added since.
    static func newFaces(_ a: DrawingAnalysis, _ later: AlignmentPlate, links: [Link], _ store: Store) -> (base: [Link], isNew: [Bool]) {
        let enclosed = a.map.enclosed(a.faces)
        for l in links.prefix(3) where l.explained > 0.06 {
            guard let p = store[l.from] else { continue }
            let all = followed(a, later, l, p)
            let earlier = all.map { (p.plate($0.island), p.overlay, $0.alignment) }
            let seen = NewFaces.compare(faces: a.faces, map: a.map, earlier: earlier), drawn = NewFaces.lines(faces: a.faces, graph: a.graph, map: a.map, earlier: earlier)
            let isNew = NewFaces.solve(faces: a.faces, graph: a.graph, evidence: seen.map(\.evidence), lines: drawn, hasOutline: a.map.hasOutline, enclosed: enclosed)
            // In a true match, whatever is not new looks exactly as before, and its lines are where they were.
            var same: Float = 0, total: Float = 0
            for (i, s) in seen.enumerated() where !isNew[i] { same += s.same; total += s.same + s.other }
            let lines = lineShare(p.plate(l.island), later, l.alignment) { i in let f = Int(a.graph.nearest[i]); return a.map.overlay[i] || (f > 0 && isNew[f - 1]) }
            let isMatch = total > 60 && (lines > 0.4 ? same > 0.55 * total : lines > 0.3 && same > 0.85 * total)
            if isMatch { return (all, isNew) }
        }
        let n = a.faces.faces.count
        guard a.map.hasOutline else { return ([], [Bool](repeating: true, count: n)) }
        // Without anything to compare with, only the red outline tells, and whatever it says nothing about is old.
        return ([], NewFaces.solve(faces: a.faces, graph: a.graph, evidence: a.faces.faces.map { -0.5 * Float($0.area).squareRoot() }, hasOutline: true, enclosed: enclosed))
    }

    /// Finds finished sub-builds among the new pieces, one list of links per copy; the same one can be there more than once.
    static func attachments(_ a: DrawingAnalysis, _ later: EarlierDrawing, isNew: [Bool], base: Int?, _ finished: [Int], _ store: Store) -> [[Link]] {
        let w = a.faces.width, h = a.faces.height
        var changed = a.graph.nearest.map { $0 > 0 && isNew[Int($0) - 1] }, out: [[Link]] = []
        for i in changed.indices where a.map.overlay[i] { changed[i] = false }
        func measure() -> (count: Int, bounds: PixelRect) {
            var n = 0, x0 = w, y0 = h, x1 = 0, y1 = 0
            for y in 0..<h { for x in 0..<w where changed[y * w + x] { n += 1; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            return (n, n > 0 ? PixelRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : PixelRect(x: 0, y: 0, width: 0, height: 0))
        }
        var fresh = measure()
        var options = finished.filter { $0 != base && store[$0].map { $0.plate.coverage >= 250 } ?? false }
        while fresh.count > 120, out.count < 8, !options.isEmpty {
            var best: (links: [Link], area: Float)?, hopeless: [Int] = []
            for j in options {
                guard let p = store[j], fresh.count * 4 > p.plate.coverage else { hopeless.append(j); continue }
                // A sub-build is made while the model waits, so it is younger than the drawing that this one continues.
                let main = p.islands.first ?? p.plate, isYoung = base.map { j > $0 } ?? false, zoom = later.zoom / p.zoom
                guard let place = Aligner.place(main, in: later.plate, changed: changed, bounds: fresh.bounds, zoom: zoom, atLeast: isYoung ? 0.33 : 0.6) else { hopeless.append(j); continue }
                var links = [Link(from: j, island: p.islands.isEmpty ? nil : 0, alignment: place)], area = place.score * Float(main.coverage)
                // The last picture of a sub-build often shows a piece just before it is put on.
                for (k, part) in p.islands.enumerated().dropFirst() {
                    guard let now = Aligner.follow(part, from: place.offset, in: later.plate, changed: changed, zoom: zoom) else { continue }
                    links.append(Link(from: j, island: k, alignment: now))
                    area += now.score * Float(part.coverage)
                }
                if area > best?.area ?? 0 { best = (links, area) }
            }
            guard let best, let p = store[best.links[0].from] else { break }
            out.append(best.links)
            options.removeAll(where: hopeless.contains)
            // What this copy covers is taken.
            for y in fresh.bounds.y..<fresh.bounds.maxY { for x in fresh.bounds.x..<fresh.bounds.maxX where changed[y * w + x] {
                for l in best.links {
                    let plate = p.plate(l.island), q = l.alignment.source(x, y)
                    if q.x >= 0, q.y >= 0, q.x < plate.width, q.y < plate.height, plate.pixels[q.y * plate.width + q.x].distance(to: plate.background) > 16 { changed[y * w + x] = false }
                }
            } }
            fresh = measure()
        }
        return out
    }

    /// For every group of pixels, how much of it looks exactly the same in an earlier drawing.
    static func agreement(_ a: DrawingAnalysis, _ p: EarlierDrawing, _ links: [Link]) -> [Float] {
        let n = a.groups.count
        var same = [Int32](repeating: 0, count: n), total = [Int32](repeating: 0, count: n)
        eachPixel(a, p, links) { i, j in
            let g = Int(a.graph.nearest[i]) - 1
            guard g >= 0 else { return }
            total[a.groups.groupOfFace[g]] += 1
            if j != nil { same[a.groups.groupOfFace[g]] += 1 }
        }
        return (0..<n).map { total[$0] > 0 ? Float(same[$0]) / Float(total[$0]) : 0 }
    }

    /// For every piece, the earlier piece that covered most of the same area.
    static func votes(_ a: DrawingAnalysis, pieceOfFace: [Int], count n: Int, _ p: EarlierDrawing, _ links: [Link]) -> [(piece: Int, share: Float)?] {
        let m = p.pieces.count
        guard m > 0 else { return [(piece: Int, share: Float)?](repeating: nil, count: n) }
        var tally = [Int32](repeating: 0, count: n * m), total = [Int32](repeating: 0, count: n)
        eachPixel(a, p, links) { i, j in
            let f = Int(a.faces.labels[i])
            guard f > 0 else { return }
            let g = pieceOfFace[f - 1]
            total[g] += 1
            if let j { let e = Int(p.pieceOfPixel[j]); if e >= 0 { tally[g * m + e] += 1 } }
        }
        return (0..<n).map { g in
            guard total[g] > 0, let best = (0..<m).max(by: { tally[g * m + $0] < tally[g * m + $1] }), tally[g * m + best] > 0 else { return nil }
            return (best, Float(tally[g * m + best]) / Float(total[g]))
        }
    }

    /// For every face, the piece it belonged to in an earlier drawing, or -1 if it was there but belonged to none; nothing if it looks different now.
    static func faceVotes(_ a: DrawingAnalysis, _ p: EarlierDrawing, _ links: [Link]) -> [Int?] {
        let n = a.faces.faces.count, m = p.pieces.count + 1
        var tally = [Int32](repeating: 0, count: n * m), total = [Int32](repeating: 0, count: n)
        eachPixel(a, p, links) { i, j in
            let f = Int(a.faces.labels[i])
            guard f > 0 else { return }
            total[f - 1] += 1
            if let j { tally[(f - 1) * m + Int(p.pieceOfPixel[j]) + 1] += 1 }
        }
        return (0..<n).map { f in
            guard total[f] > 1, let best = (0..<m).max(by: { tally[f * m + $0] < tally[f * m + $1] }), tally[f * m + best] * 2 > total[f] else { return nil }
            return best - 1
        }
    }

    /// Visits every second pixel of a drawing, together with the pixel of the earlier drawing that shows the same thing, if any.
    private static func eachPixel(_ a: DrawingAnalysis, _ p: EarlierDrawing, _ links: [Link], _ body: (Int, Int?) -> Void) {
        let w = a.faces.width, h = a.faces.height
        let earlier = links.map { (pixels: p.plate($0.island).pixels, alignment: $0.alignment) }
        for y in 0..<h { for x in stride(from: y % 2, to: w, by: 2) {
            let i = y * w + x
            guard !a.map.overlay[i] else { continue }
            var match: Int?
            for e in earlier {
                let q = e.alignment.source(x, y)
                guard q.x >= 0, q.y >= 0, q.x < p.plate.width, q.y < p.plate.height else { continue }
                let j = q.y * p.plate.width + q.x
                if e.pixels[j].distance(to: a.map.colors[i]) <= 40 { match = j; break }
            }
            body(i, match)
        } }
    }
}
