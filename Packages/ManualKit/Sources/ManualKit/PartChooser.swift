import Foundation

/// Decides which part a piece in a drawing is, given the parts its step calls for.
struct PartChooser: Sendable {
    struct Choice: Sendable {
        /// Catalogue entries, best first.
        var candidates: [Int]
        var isCertain: Bool
        var basis: Basis
    }

    let models: [PartModel]
    /// Parts called for by each step.
    let wanted: [Int: [SceneSolver.Wanted]]

    init(models: [PartModel], needs: [Int: [(entry: Int, quantity: Int)]]) {
        self.models = models
        wanted = needs.mapValues { $0.map { .init(entry: $0.entry, quantity: $0.quantity) } }
    }

    /// What the solver found, as a choice between catalogue entries.
    func choice(_ p: SceneSolver.Piece, entries: [Int]) -> Choice {
        let list = p.ranking.map { entries[$0.part] }
        // Only one part has this colour, or one outline fits clearly better than all others.
        let isCertain = list.count == 1 || p.isExplained && isClear(fit: p.fit, area: p.area, rivals: p.ranking.dropFirst().map { (entries[$0.part], $0.loss) }, entry: list[0])
        return Choice(candidates: list, isCertain: isCertain, basis: list.count == 1 ? .color : p.isExplained ? .outline : .leftover)
    }

    /// Whether an outline that fits settles which part a piece is. `fit` is 0 for a perfect match and falls from there; `loss` is how much worse a rival is.
    func isClear(fit: Float, area: Float, rivals: [(entry: Int, loss: Float)], entry: Int) -> Bool {
        // The limits come from pieces that are known by their colour alone: with them, more than nine out of ten are right, and nearly all large ones.
        let isLarge = area >= 600
        guard (rivals.map(\.loss).min() ?? 99) >= (isLarge ? 1 : 2) else { return false }
        // A rival whose shape is not known never fits well, which says nothing about whether it is the one.
        guard let unknown = rivals.filter({ !models[$0.entry].hasKnownBody }).map(\.loss).min() else { return fit >= -3 }
        return unknown >= (isLarge ? 3 : 4) && fit >= -1 && models[entry].hasKnownBody
    }

    /// Prepares the pieces that `isIncluded` picks for the solver, with the parts of `entries` that have their colour.
    func scene(_ a: DrawingAnalysis, _ facts: [PieceFacts], entries: [Int], zoom: Float, scale: Float, isIncluded: (Int) -> Bool) -> (Scene, candidates: [[Int]]) {
        let (candidates, lights, tints) = colors(a, facts, entries: entries, isIncluded: isIncluded)
        return (Scene(a, candidates: candidates, lights: lights, tints: tints, partCount: entries.count, scale: scale, zoom: zoom), candidates)
    }

    /// For every piece: positions of the parts with its colour, brightness of a level surface, and a number for the colour.
    func colors(_ a: DrawingAnalysis, _ facts: [PieceFacts], entries: [Int], isIncluded: (Int) -> Bool) -> (candidates: [[Int]], lights: [Float], tints: [Int]) {
        let n = a.groups.count
        var candidates = [[Int]](repeating: [], count: n), lights = [Float](repeating: 0, count: n), tints = [Int](repeating: -1, count: n), seen: [[Int]] = []
        for g in 0..<n where facts[g].area >= 10 && isIncluded(g) {
            let fit = fitting(facts[g].color, among: entries)
            guard !fit.isEmpty else { continue }
            candidates[g] = entries.indices.filter { fit.contains(entries[$0]) }
            tints[g] = seen.firstIndex(of: fit) ?? { seen.append(fit); return seen.count - 1 }()
        }
        // Some drawings are a little brighter than the parts boxes. Stud tops are always level, so they show by how much.
        var caps = [[Float]](repeating: [], count: seen.count)
        for (f, face) in a.faces.faces.enumerated() where a.groups.isStud[f] == .top && face.area >= 30 && !seen.isEmpty {
            if let t = seen.firstIndex(of: fitting(face.color, among: entries)) { caps[t].append(Float(face.color.luma)) }
        }
        let bright = seen.indices.map { t -> Float in
            let usual = light(of: seen[t])
            guard caps[t].count >= 2, usual > 0 else { return usual }
            let own = caps[t].sorted()[caps[t].count / 2]
            return abs(own / usual - 1) < 0.09 ? own : usual
        }
        for g in 0..<n where tints[g] >= 0 { lights[g] = bright[tints[g]] }
        return (candidates, lights, tints)
    }

    /// Brightness of a level surface in the colour that these parts share.
    func light(of entries: [Int]) -> Float {
        let known = entries.map { models[$0].light }.filter { $0 > 0 }.sorted()
        return known.isEmpty ? 0 : known[known.count / 2]
    }

    /// Entries whose plastic could have this colour.
    func fitting(_ color: RGB, among entries: [Int]) -> [Int] {
        let tints = entries.map { (entry: $0, distance: models[$0].colorDistance(to: color)) }
        let close = tints.filter { $0.distance <= 24 + 0.08 * Float(color.luma) }
        if close.isEmpty, let nearest = tints.map(\.distance).min(), nearest < 60 { return tints.filter { $0.distance <= nearest + 12 }.map(\.entry) }
        return close.map(\.entry)
    }
}
