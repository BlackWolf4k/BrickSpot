import BrickParts
import Foundation
import simd

/// Finds the parts of a set among loose pieces on a table.
public final class Finder: Sendable {
    public struct Part: Sendable {
        public let id: Int, color: Int
        /// Number of pieces in the set.
        public let quantity: Int
        /// Nothing when it is not known, or when the part bends, like a cable.
        let shape: Shape?
        public let isFlexible: Bool

        /// Whether only the colour differs, if anything.
        func hasShape(of o: Part) -> Bool { shape != nil && shape?.title == o.shape?.title && shape?.corners.count == o.shape?.corners.count && shape?.isClear == o.shape?.isClear }

        /// `title` and `mesh` as in the part library.
        init(id: Int, title: String, mesh: Mesh?, color: Int, quantity: Int, isClear: Bool = false, isPrinted: Bool = false) {
            self.id = id; self.color = color; self.quantity = quantity
            isFlexible = title.firstMatch(of: /Flexible|Cable|String|Hose/) != nil
            shape = isFlexible ? nil : mesh.flatMap { Shape(title: title, mesh: $0, isClear: isClear, isPrinted: isPrinted) }
        }

        /// Whether it can be looked for at all.
        public var isKnown: Bool { shape != nil || isFlexible }

        /// Whether it is made of clear plastic.
        public var isClear: Bool { shape?.isClear ?? false }
    }

    /// A place where a part seems to lie.
    public struct Find: Sendable, Identifiable {
        public enum Certainty: Sendable { case sure, maybe }

        public let id: Int
        public let certainty: Certainty
        /// How well the photo fits: above zero it is more likely there than not, as long as no other part fits better.
        public let score: Float
        /// How closely the photo matches the part, from 0 to 1, leaving aside that other parts may look the same.
        public var match: Float { Finder.match(score) }
        /// How likely it is that the part lies there, with everything else taken into account that may lie there instead.
        public let chance: Float
        /// Its outline, and the middle of it, in pixels of the photo.
        public let outline: [SIMD2<Float>], middle: SIMD2<Float>
        /// Other parts that may just as well be what lies there, best first.
        public let rivals: [Int]
    }

    public let parts: [Part]
    let plastics: [Plastic.Light: Plastic]
    /// What each kind of pixel says about every colour, by how the light falls.
    private let evidence = Kept<Key, [Int?: [Float]]>()
    private struct Key: Hashable { let source: Plastic.Light, light: TableLight }

    /// `kit` lists the element numbers of a set, and how many pieces of each there are. Works out all shapes, which takes about a second.
    public convenience init(kit: [(id: Int, number: String, quantity: Int)], library: PartLibrary) {
        let parts = Parallel.map(kit.count) { k -> Part in
            let e = library.element(kit[k].number)
            return Part(id: kit[k].id, title: e.map { library.title(of: $0.file) } ?? "", mesh: e.flatMap { library.mesh($0.file) }, color: e?.color ?? -1, quantity: kit[k].quantity,
                        isClear: e.flatMap { library.palette[$0.color] }?.isClear ?? false, isPrinted: e?.isPrinted ?? false)
        }
        self.init(parts: parts, palette: library.palette)
    }

    init(parts: [Part], palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)]) {
        self.parts = parts
        var colors: [Int: Int] = [:]
        for p in parts { colors[p.color, default: 0] += p.quantity }
        plastics = [.flash: Plastic(colors: colors, palette: palette, light: .flash), .room: Plastic(colors: colors, palette: palette, light: .room)]
    }

    /// What the pixels of a look say about a colour, or without one about the plain table.
    func evidence(_ color: Int?, in look: Look) -> Evidence {
        look.evidence(for: color) { table(color, $0, $1) }
    }

    private func table(_ color: Int?, _ source: Plastic.Light, _ light: TableLight) -> [Float] {
        let all = evidence[Key(source: source, light: light), { self.plastics[source]!.evidence(in: light) }]
        return all[color] ?? [Float](repeating: 0, count: Plastic.bins * Plastic.bins * Plastic.bins)
    }

    /// How much speaks for a part being where it was fitted: above zero it is more likely there than not.
    func score(_ f: Fit, _ k: Int, in look: Look, besides other: SearchScene? = nil) -> Float {
        let part = parts[k], shape = part.shape!, w = Weights.learned(look.source, isClear: shape.isClear)
        let t = look.scene.traits(f.view, shape, f.placement, evidence(part.color, in: look), table: evidence(nil, in: look), besides: other).values, size = max(20, t[..<15].reduce(0, +))
        // However well the shape fits, another colour is another part. Clear plastic, though, takes on some of what lies below it.
        let faces = t[Traits.faces], contrary = (t[38] + t[39] + t[44] + t[45]) / max(1, faces.reduce(0, +))
        guard contrary < (look.source == .flash ? 0.5 : 0.66) + (shape.isClear ? 0.15 : 0) else { return -9 }
        let sum = pow(60 / size, 0.25) * zip(w.traits, t).reduce(0) { $0 + $1.0 * $1.1 }
        let lean = simd_length(f.tilt) * 180 / .pi, leans: Float = lean > 0.05 || abs(f.rise) > 0.05 ? 1 : 0
        let more = [-leans, -leans * lean / 10, -leans * abs(f.rise) / 10, log(max(0.02, shape.poses[f.pose].alike)) / 2, log(Float(part.quantity)) / 2, log(size / 60), 1]
        return sum + zip(w.extra, more).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// All places where a part may lie, the best first, not yet compared with other parts.
    func sightings(_ k: Int, in look: Look, near cells: [Bool]? = nil) -> [Sighting] {
        guard let shape = parts[k].shape else { return [] }
        _ = evidence(nil, in: look)
        let fits = look.scene.search(shape, evidence: evidence(parts[k].color, in: look), near: cells)
        // Clear pieces are full of lines, and hardly any of their fits is far off.
        let found = shape.isClear ? Array(fits.apart(0.75).prefix(90)) : fits
        let all = Parallel.map(found.count) { Sighting(part: k, fit: found[$0], score: score(found[$0], k, in: look)) }.filter { $0.score > -8 }.sorted { $0.score > $1.score }
        // Several for each place, and only one piece can lie there. What was learned tells best which of them is right.
        var out: [Sighting] = []
        for s in all where out.count < 30 && !out.contains(where: { $0.fit.view.overlap(s.fit.view) > 0.35 }) { out.append(s) }
        return out
    }

    /// Many edges of a piece run in parallel, a millimetre or two apart, and a fit may have caught the wrong ones. Tries again from next to it.
    func polished(_ s: Sighting, in look: Look) -> Sighting {
        let scene = look.scene, shape = parts[s.part].shape!, evidence = evidence(parts[s.part].color, in: look), at = s.fit.placement.at
        let q = s.fit.placement.turn * shape.poses[s.fit.pose].turn.inverse, yaw = 2 * atan2(q.imag.z, q.real)
        let fits = Parallel.map(8) { i -> Sighting? in
            let a = yaw + Float(i) * .pi / 4, d = SIMD2(cos(a), sin(a)) * (i % 2 == 0 ? 1 : 1.4)
            let g = Guess(pose: s.fit.pose, angle: yaw, at: scene.overhead(SIMD3(at.x + d.x, at.y + d.y, 0)) + scene.center, score: 0)
            guard let fit = scene.fit(shape, g, evidence: evidence), fit.view.overlap(s.fit.view) > 0.6 else { return nil }
            return Sighting(part: s.part, fit: fit, score: score(fit, s.part, in: look))
        }
        return ([s] + fits.compactMap(\.self)).max { $0.score < $1.score }!
    }

    // MARK: Other parts at the same place

    /// Colours that the pixels under a piece may just as well have.
    private func colors(like s: Sighting, in look: Look) -> [Int] {
        let v = s.fit.view, scene = look.scene, all = (0..<(v.width * v.height)).filter { v.triangles[$0] >= 0 && v.marks[$0] == 0 }
        let pixels = stride(from: 0, to: all.count, by: max(1, all.count / 300)).compactMap { i -> Int? in
            let q = SIMD2(Float(all[i] % v.width) + 0.5, Float(all[i] / v.width) + 0.5) + v.corner + scene.center
            guard q.x >= 0, q.y >= 0, Int(q.x) < scene.width, Int(q.y) < scene.height else { return nil }
            return Int(q.y) * scene.width + Int(q.x)
        }
        func fits(_ c: Int) -> Float { look.evidence(for: c, at: pixels) { table(c, $0, $1) } }
        let own = fits(parts[s.part].color)
        return Set(parts.map(\.color)).filter { $0 == parts[s.part].color || fits($0) > own - 0.7 }.sorted()
    }

    /// How other parts are laid over a place: with their sides along those of the piece found there, which is quick, or at any angle, which
    /// only matters where sides run askew.
    enum Turn { case along, askew }

    /// The best other parts at the place of `s`, best first. There is time for some guesses only, and those of `expected` parts come first.
    func rivals(of s: Sighting, _ turn: Turn, in look: Look, expected: Set<Int>? = nil) -> [Sighting] {
        let part = parts[s.part], shape = part.shape!, f = s.fit, own = shape.poses[f.pose], scene = look.scene
        let q = f.placement.turn * own.turn.inverse, yaw = 2 * atan2(q.imag.z, q.real), angles = turn == .along ? (0..<4).map { yaw + Float($0) * .pi / 2 } : (0..<36).map { yaw + Float($0) * .pi / 18 }
        let at = scene.overhead(SIMD3(f.placement.at.x, f.placement.at.y, 0)) + scene.center, colors = colors(like: s, in: look)
        // Smaller ones do not explain the whole outline, but nothing else can be where they surely are. Only what covers little of it may lie on top.
        let others = parts.indices.compactMap { k -> (part: Int, poses: [Int])? in
            guard k != s.part, colors.contains(parts[k].color), let shape = parts[k].shape else { return nil }
            let poses = shape.poses.indices.filter { i in
                let size = shape.poses[i].size
                guard size.x > 0.4 * own.size.x, size.y > 0.4 * own.size.y, size.x * size.y > 0.4 * own.size.x * own.size.y else { return false }
                return (max(own.askew, shape.poses[i].askew) < 0.15) == (turn == .along)
            }
            return poses.isEmpty ? nil : (k, poses)
        }
        for c in Set(others.map { parts[$0.part].color }) { _ = evidence(c, in: look) }
        let least = (scene.scan(shape, colors: evidence(part.color, in: look).map, around: at, reach: 12, angles: [yaw], poses: [f.pose], limit: 1).first?.score ?? 0.5) - (turn == .along ? 0.08 : 0.14)
        let all = Parallel.map(others.count) { i -> [(part: Int, guess: Guess)] in
            let (k, poses) = others[i], shape = parts[k].shape!
            func scan(_ poses: [Int], _ limit: Int) -> [Guess] {
                // Longer ones may reach beyond it on either side.
                guard let further = poses.map({ abs(shape.poses[$0].size.x - own.size.x) }).max() else { return [] }
                return scene.scan(shape, colors: evidence(parts[k].color, in: look).map, around: at, reach: min(150, (further / 2 + 4) * SearchScene.density), angles: angles, poses: poses, limit: limit)
            }
            // The piece may only be a corner of something larger, which is therefore tried on every side that it can lie on: at first sight the
            // wrong one often looks better. What has the same size is laid exactly over the piece below, on every side as well.
            var larger: [Int] = [], rest: [Int] = []
            for p in poses {
                let d = shape.poses[p].size - own.size
                if min(d.x, d.y) > -1.5, max(d.x, d.y) > 1.5 { larger.append(p) } else { rest.append(p) }
            }
            return (scan(rest, 4) + larger.flatMap { scan([$0], 2) }).filter { $0.score > least }.map { (k, $0) }
        }
        func rank(_ g: (part: Int, guess: Guess)) -> Float { g.guess.score + (expected?.contains(parts[g.part].id) == true ? 0.1 : 0) }
        let guesses = all.flatMap { $0 }.sorted { rank($0) > rank($1) }.prefix(48)
        // Parts with the same outline differ in small things only. Where they end up must not be a matter of luck, so they are also laid exactly
        // over the piece. What is taller seems to lie further out.
        let isSquare = own.size.x - own.size.y < 1.5, high = scene.overhead.distance - own.top - f.rise
        let covers = turn == .askew ? [] : others.flatMap { k, poses in poses.flatMap { p -> [(part: Int, guess: Guess)] in
            let pose = parts[k].shape!.poses[p], place = SIMD2(f.placement.at.x, f.placement.at.y) * ((scene.overhead.distance - pose.top) / high)
            guard abs(pose.size.x - own.size.x) < 1.5, abs(pose.size.y - own.size.y) < 1.5 else { return [] }
            return (0..<(isSquare ? 4 : 2)).map { (k, Guess(pose: p, angle: yaw + Float($0) * (isSquare ? .pi / 2 : .pi), at: scene.overhead(SIMD3(place.x, place.y, 0)) + scene.center, score: 1)) }
        } }
        let starts = covers + guesses
        // The same thing in another colour lies exactly as this one does. Laying anything else over the photo takes the most time.
        let twins = turn == .askew ? [] : parts.indices.filter { $0 != s.part && colors.contains(parts[$0].color) && parts[$0].hasShape(of: part) }
        let fits = Parallel.map(twins.count + starts.count) { i -> Sighting? in
            if i < twins.count {
                var fit = f
                fit.marks = scene.marks(f.view, evidence(parts[twins[i]].color, in: look))
                return Sighting(part: twins[i], fit: fit, score: score(fit, twins[i], in: look))
            }
            let (k, g) = starts[i - twins.count], shape = parts[k].shape!
            guard let fit = scene.fit(shape, g, evidence: evidence(parts[k].color, in: look)), fit.view.overlap(f.view) > 0.6 else { return nil }
            return Sighting(part: k, fit: fit, score: score(fit, k, in: look))
        }
        return Dictionary(grouping: fits.compactMap { $0 }, by: \.part).values.map { $0.max { $0.score < $1.score }! }.filter { $0.score > -8 }
            .map { $0.score > s.score - 6 && !parts[$0.part].hasShape(of: part) ? polished($0, in: look) : $0 }.sorted { $0.score > $1.score }
    }

    /// Clear pieces are full of lines, so a smaller one often seems to lie inside a larger one. These are the larger ones there that explain the
    /// outline of the smaller one as well, one for each part.
    func larger(than s: Sighting, in look: Look) -> [Sighting] {
        let shape = parts[s.part].shape!, scene = look.scene
        guard shape.isClear else { return [] }
        let outline = s.fit.view.outline.filter { scene.line(near: $0.at + scene.center, $0.normal, reach: 2).clarity > 0.3 }
        guard !outline.isEmpty else { return [] }
        return parts.indices.filter { parts[$0].color == parts[s.part].color && parts[$0].shape?.spread ?? 0 > 1.4 * shape.spread }.compactMap { k in
            look.clear[k, { sightings(k, in: look).filter { $0.score > 0 } }].filter { o in
                o.fit.view.overlap(s.fit.view) > 0.9 && outline.count { o.fit.view.hasLine(near: $0.at) } > outline.count * 9 / 10
            }.max { $0.score < $1.score }
        }
    }

    /// The parts that explain best what lies at a pixel of the photo.
    public func identify(at pixel: SIMD2<Float>, in look: Look, count: Int = 6) -> [(id: Int, score: Float, outline: [SIMD2<Float>])] {
        let scene = look.scene, at = scene.turnedPoint(pixel), angles = (0..<72).map { Float($0) * .pi / 36 }
        let known = parts.indices.filter { parts[$0].shape != nil }
        for c in Set(known.map { parts[$0].color }) { _ = evidence(c, in: look) }
        let found = Parallel.map(known.count) { i -> Sighting? in
            let k = known[i], shape = parts[k].shape!, evidence = evidence(parts[k].color, in: look)
            let fits = scene.scan(shape, colors: evidence.map, around: at, reach: min(90, shape.radius * SearchScene.density * 0.8), angles: angles, poses: Array(shape.poses.indices), limit: 6)
                .compactMap { scene.fit(shape, $0, evidence: evidence) }.filter { $0.view.covers(at - scene.center) }
            return fits.max { $0.marks.total < $1.marks.total }.map { Sighting(part: k, fit: $0, score: score($0, k, in: look)) }
        }
        return found.compactMap { $0 }.sorted { $0.score > $1.score }.prefix(count).map { (parts[$0.part].id, $0.score, find($0, id: 0, .maybe, [], in: look).outline) }
    }

    /// How a part lies at a pixel of the photo if somebody knows that it is there, whatever the search thinks of the place; nil if it cannot be
    /// made to fit at all.
    public func find(_ id: Int, at pixel: SIMD2<Float>, in look: Look) -> Find? {
        guard let k = parts.firstIndex(where: { $0.id == id }), let shape = parts[k].shape else { return nil }
        let scene = look.scene, at = scene.turnedPoint(pixel), evidence = evidence(parts[k].color, in: look)
        let spots = scene.scan(shape, colors: evidence.map, around: at, reach: min(90, shape.radius * SearchScene.density * 0.8), angles: (0..<72).map { Float($0) * .pi / 36 }, poses: Array(shape.poses.indices), limit: 12)
        let fits = Parallel.map(spots.count) { scene.fit(shape, spots[$0], evidence: evidence) }.compactMap { $0 }.filter { $0.view.covers(at - scene.center) }
        return fits.map { Sighting(part: k, fit: $0, score: score($0, k, in: look)) }.max { $0.score < $1.score }.map { find($0, id: 0, .sure, [], in: look) }
    }

    /// What lies on the table, as far as it can be told: the best explanation of every place, and what else it may be. For labelling pictures.
    public func everything(in look: Look) -> [(find: Find, others: [(id: Int, score: Float)])] {
        let all = parts.indices.filter { parts[$0].shape != nil }.flatMap { sightings($0, in: look) }.filter { $0.score > -3 }.sorted { $0.score > $1.score }
        var out: [(Sighting, [Sighting])] = []
        for s in all {
            if let i = out.firstIndex(where: { $0.0.fit.view.overlap(s.fit.view) > 0.4 }) { if s.score > out[i].0.score - 1.5, !out[i].1.contains(where: { $0.part == s.part }) { out[i].1.append(s) } } else { out.append((s, [])) }
        }
        return out.map { s, o in (find(s, id: 0, .maybe, [], in: look), [(parts[s.part].id, s.score)] + o.map { (parts[$0.part].id, $0.score) }) }
    }

    // MARK: Search

    /// The places where a part lies or may lie, best first. If `cells` of a `Glance` at the photo are given, only pieces that touch them matter.
    /// If it is known which parts are `expected` on the table, others that look the same are less likely to be what lies at a place.
    /// It ends early when its task is cancelled; what it returns then means nothing.
    public func find(_ id: Int, in look: Look, near cells: [Bool]? = nil, expected: Set<Int>? = nil) -> [Find] {
        guard let k = parts.firstIndex(where: { $0.id == id }) else { return [] }
        guard parts[k].shape != nil else { return parts[k].isFlexible ? cables(k, in: look) : [] }
        let quantity = parts[k].quantity, limit = sureChance(parts[k].color, look.source), least = min(limit, Rules.fair)
        // What hardly matches would not be shown, whatever else may lie there. But a little more is often to be gained by laying it over again.
        let all = Array(sightings(k, in: look, near: cells).prefix(quantity + 6).prefix { $0.score >= -2 })
        @Sendable func weighed(_ s: Sighting) -> Sighting {
            var out = confirmed(s, in: look)
            if let expected, !expected.contains(parts[s.part].id) { out.score -= Self.unexpected }
            return out
        }
        // Most of the time goes into comparing each place with everything else that may lie there. A few at once keep all cores busy.
        var out: [(sighting: Sighting, chance: Float, rivals: [Sighting])] = []
        for i in stride(from: 0, to: all.count, by: Self.atOnce) where !Task.isCancelled {
            out += Parallel.map(min(Self.atOnce, all.count - i)) { j in
                let found = polished(all[i + j], in: look), s = confirmed(found, in: look), isApart = isApart(found, in: look)
                guard isApart || Self.match(s.score) > least else { return nil }
                var rivals = (rivals(of: found, .along, in: look, expected: expected) + larger(than: found, in: look)).map(weighed)
                guard Self.chance(s, Self.best(rivals), isApart: isApart) > Rules.doubtful.alone else { return nil }
                rivals = Self.best(rivals + self.rivals(of: found, .askew, in: look, expected: expected).map(weighed))
                let chance = Self.chance(s, rivals, isApart: isApart)
                return chance > Rules.doubtful.alone ? (s, chance, rivals) : nil
            }.compactMap { $0 }
        }
        return out.filter { !isOnCable($0.sighting, in: look) }.sorted { $0.chance > $1.chance }.prefix(quantity + 2).enumerated().map { i, o in
            find(o.sighting, id: i, o.chance > limit ? .sure : .maybe, o.rivals.prefix(4).filter { $0.score > o.sighting.score - 0.8 }.map { parts[$0.part].id }, in: look, chance: o.chance)
        }
    }

    private static let atOnce = 4

    /// A part that is not expected on the table is taken to be there ten times less often than its looks say.
    private static let unexpected: Float = 2.3

    /// How closely the photo matches a part, whatever else may look the same.
    private static func match(_ score: Float) -> Float { 1 / (1 + exp(-score)) }

    /// How much room light has to say about what the flash shows, and what it says about a piece that it shows neither well nor badly.
    private static let second: (share: Float, usual: Float) = (0.4, -1)

    /// Rates a place in a photo with flash once more, by what it looks like in both lights. The flash shows edges more clearly, but what only
    /// looks like an edge is a shadow in one of the pictures or a glare in the other, and hardly ever at the same place in both.
    private func confirmed(_ s: Sighting, in look: Look) -> Sighting {
        guard let room = look.inRoomLight, s.score > -8 else { return s }
        var out = s
        let other = score(s.fit, s.part, in: room, besides: look.scene)
        out.score = score(s.fit, s.part, in: look, besides: room.scene) + Self.second.share * (max(-4, min(8, other)) - Self.second.usual)
        return out
    }

    /// What speaks most for each part, best first. A part that fits in several ways is still one part.
    private static func best(_ all: [Sighting]) -> [Sighting] { Dictionary(grouping: all, by: \.part).values.map { $0.max { $0.score < $1.score }! }.sorted { $0.score > $1.score } }

    /// How likely it is that this part lies there, and neither another one nor none at all. The scores were learned for just that.
    private static func chance(_ s: Sighting, _ rivals: [Sighting], isApart: Bool) -> Float {
        let e = exp(s.score)
        return e / ((isApart ? nothingApart : 1) + e + rivals.reduce(0) { $0 + exp($1.score) })
    }

    /// How much still speaks for nothing at all, where a piece seems to lie apart from the others; 1 elsewhere.
    private static let nothingApart: Float = 0.05

    /// Whether a piece would lie apart from all others there: its whole outline can be seen, and around it there is only the table. A small piece
    /// shows little that speaks for it, and in a pile the same lines may belong to something larger. Here they cannot. Some piece of just this shape
    /// lies there, and only which one is open.
    private func isApart(_ s: Sighting, in look: Look) -> Bool {
        let scene = look.scene, table = evidence(nil, in: look), own = evidence(parts[s.part].color, in: look), bare = [scene.bare] + (look.inRoomLight.map { [$0.scene.bare] } ?? [])
        // What looks like the table itself cannot be told from it.
        guard own.ofTable < -1.5 else { return false }
        /// Right beside a piece there may be a narrow shadow, or a shine from its walls, but hardly ever in both lights.
        func isFree(_ q: SIMD2<Float>) -> Bool {
            guard q.x >= 0, q.y >= 0, Int(q.x) < scene.width, Int(q.y) < scene.height else { return false }
            let i = Int(q.y) * scene.width + Int(q.x)
            return table[i] > max(0, own[i]) || bare.contains { $0[i] }
        }
        var all: Float = 0, seen: Float = 0, free: Float = 0
        for p in s.fit.view.outline {
            let q = p.at + scene.center
            all += p.length
            seen += min(1, scene.line(near: q, p.normal, reach: 2).clarity / 0.6) * p.length
            if isFree(q + p.normal * 4) || isFree(q + p.normal * 6) || isFree(q + p.normal * 8) { free += p.length }
        }
        // Where more of it touches something, that is often just a piece of which this is a part.
        return free > 0.85 * all && seen > 0.85 * all
    }

    /// From which chance on a place counts as sure. What colours look like in room light that were never seen on a table is anybody's guess.
    private func sureChance(_ color: Int, _ source: Plastic.Light) -> Float {
        source == .flash ? Rules.sure.flash : plastics[.room]!.isGuessed.contains(color) ? Rules.sure.guessed : Rules.sure.room
    }

    /// Cables never look like their drawing, but they are long and thin, and hardly anything else of their colour is.
    private func cables(_ k: Int, in look: Look) -> [Find] {
        let scene = look.scene, evidence = evidence(parts[k].color, in: look), w = scene.width / 2, h = scene.height / 2, millimetre = 2 / SearchScene.density
        var isPart = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { isPart[y * w + x] = evidence[2 * y * scene.width + 2 * x] > 0 } }
        return Contour.around({ isPart[$1 * w + $0] }, width: w, height: h).filter { line in
            // From one end to the other, or as far as it shows, and how thick that makes it.
            let area = abs(Contour.area(line)) * millimetre * millimetre, middle = line.reduce(.zero, +) / Float(max(1, line.count))
            guard let end = line.max(by: { simd_distance($0, middle) < simd_distance($1, middle) }) else { return false }
            let length = line.map { simd_distance($0, end) }.max()! * millimetre
            return length > 60 && area / length < 5
        }.prefix(parts[k].quantity).enumerated().map { i, line in
            let outline = Contour.smooth(line).map { scene.photoPoint($0 * 2) }
            return Find(id: i, certainty: .sure, score: 1, chance: 1, outline: outline, middle: outline.reduce(.zero, +) / Float(max(1, outline.count)), rivals: [])
        }
    }

    /// Whether a cable lies there already. Its end may well be taken for an axle, which is a little thicker, so the rim does not count.
    private func isOnCable(_ s: Sighting, in look: Look) -> Bool {
        let cables = parts.indices.filter { parts[$0].isFlexible }.flatMap { k in look.cables[k, { self.cables(k, in: look).map(\.outline) }] }
        let v = s.fit.view, scene = look.scene, rim = [SIMD2<Float>(6, 0), SIMD2(-6, 0), SIMD2(0, 6), SIMD2(0, -6)]
        let points = cables.isEmpty ? [] : stride(from: 0, to: v.width * v.height, by: 5).compactMap { k -> SIMD2<Float>? in
            let q = SIMD2(Float(k % v.width), Float(k / v.width)) + 0.5 + v.corner
            return rim.allSatisfy { v.covers(q + $0) } ? scene.photoPoint(q + scene.center) : nil
        }
        return cables.contains { line in points.count { Contour.contains(line, $0) } > points.count / 2 }
    }

    private func find(_ s: Sighting, id: Int, _ certainty: Find.Certainty, _ rivals: [Int], in look: Look, chance: Float = 1) -> Find {
        let v = s.fit.view, scene = look.scene
        let line = Contour.around({ v.triangles[$1 * v.width + $0] >= 0 }, width: v.width, height: v.height).first.map { Contour.smooth($0) } ?? []
        return Find(id: id, certainty: certainty, score: s.score, chance: chance, outline: line.map { scene.photoPoint($0 + v.corner + scene.center) }, middle: scene.photoPoint(v.middle + scene.center), rivals: rivals)
    }
}

extension PieceView {
    /// Middle of all it covers, counted from below the camera.
    var middle: SIMD2<Float> {
        var sum = SIMD2<Float>.zero, n: Float = 0
        for y in 0..<height { for x in 0..<width where triangles[y * width + x] >= 0 { sum += SIMD2(Float(x), Float(y)) + 0.5; n += 1 } }
        return sum / max(1, n) + corner
    }

    /// Whether a pixel, counted from below the camera, belongs to the piece.
    func covers(_ q: SIMD2<Float>) -> Bool {
        let x = Int((q.x - corner.x).rounded(.down)), y = Int((q.y - corner.y).rounded(.down))
        return x >= 0 && y >= 0 && x < width && y < height && triangles[y * width + x] >= 0
    }

    /// Whether another view covers the same place and has the same lines, as far as the pixels allow.
    func isSame(as o: PieceView) -> Bool {
        guard abs(width - o.width) <= 1, abs(height - o.height) <= 1, simd_reduce_max(simd_abs(corner - o.corner)) <= 1 else { return false }
        func misses(_ a: PieceView, _ b: PieceView) -> Bool {
            let lines = (a.outline + a.inner).filter { $0.strength > 0.3 }
            return lines.count { !b.hasLine(near: $0.at, reach: 1) } > lines.count / 25
        }
        return overlap(o) > 0.92 && !misses(self, o) && !misses(o, self)
    }

    /// Whether the piece has a line within three pixels of a place, counted from below the camera.
    func hasLine(near q: SIMD2<Float>, reach r: Int = 3) -> Bool {
        let x = Int(q.x - corner.x), y = Int(q.y - corner.y)
        for b in y - r...y + r where b >= 0 && b < height { for a in x - r...x + r where a >= 0 && a < width && marks[b * width + a] != 0 { return true } }
        return false
    }
}

/// Values that are worked out once and then kept. Different values may be worked out at the same time.
final class Kept<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private var values: [Key: Value] = [:]
    private let lock = NSLock()

    subscript(_ key: Key, _ make: () -> Value) -> Value {
        if let v = lock.withLock({ values[key] }) { return v }
        let v = make()
        return lock.withLock { if let first = values[key] { return first }; values[key] = v; return v }
    }
}
