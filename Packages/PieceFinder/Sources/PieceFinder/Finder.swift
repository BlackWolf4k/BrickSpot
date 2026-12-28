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
        let shape: Shape?, isFlexible: Bool

        /// `title` and `mesh` as in the part library.
        init(id: Int, title: String, mesh: Mesh?, color: Int, quantity: Int) {
            self.id = id; self.color = color; self.quantity = quantity
            isFlexible = title.firstMatch(of: /Flexible|Cable|String|Hose/) != nil
            shape = isFlexible ? nil : mesh.flatMap { Shape(title: title, mesh: $0) }
        }

        /// Whether it can be looked for at all.
        public var isKnown: Bool { shape != nil || isFlexible }
    }

    /// A place where a part seems to lie.
    public struct Find: Sendable, Identifiable {
        public enum Certainty: Sendable { case sure, maybe }

        public let id: Int
        public let certainty: Certainty
        /// Above zero it is more likely there than not.
        public let score: Float
        /// Its outline, and the middle of it, in pixels of the photo.
        public let outline: [SIMD2<Float>], middle: SIMD2<Float>
        /// Other parts that may just as well be what lies there, best first.
        public let rivals: [Int]
    }

    /// What several looks at the same table show together, the best look first. A piece that only one of them is sure of is there all the same;
    /// finds are the same piece if they lie `within` so many pixels.
    public static func merged(_ looks: [[Find]], within: Float) -> [Find] {
        var out: [Find] = []
        let sure = looks.joined().filter { $0.certainty == .sure }, doubtful = looks.first?.filter { $0.certainty == .maybe } ?? []
        for f in sure + doubtful where !out.contains(where: { simd_distance($0.middle, f.middle) < within }) { out.append(f) }
        return out
    }

    public let parts: [Part]
    private let plastics: [Plastic.Light: Plastic]
    private let evidence = Kept<Key, [Float]>()
    private struct Key: Hashable { let light: Plastic.Light, color: Int }

    /// `kit` lists the element numbers of a set, and how many pieces of each there are. Works out all shapes, which takes about a second.
    public convenience init(kit: [(id: Int, number: String, quantity: Int)], library: PartLibrary) {
        let parts = Parallel.map(kit.count) { k -> Part in
            let e = library.element(kit[k].number)
            return Part(id: kit[k].id, title: e.map { library.title(of: $0.file) } ?? "", mesh: e.flatMap { library.mesh($0.file) }, color: e?.color ?? -1, quantity: kit[k].quantity)
        }
        self.init(parts: parts, palette: library.palette)
    }

    init(parts: [Part], palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)]) {
        self.parts = parts
        var colors: [Int: Int] = [:]
        for p in parts { colors[p.color, default: 0] += p.quantity }
        plastics = [.flash: Plastic(colors: colors, palette: palette, light: .flash), .room: Plastic(colors: colors, palette: palette, light: .room)]
    }

    func evidence(_ color: Int, _ light: Plastic.Light) -> [Float] { evidence[Key(light: light, color: color), { self.plastics[light]!.evidence(for: color) }] }

    /// How much speaks for a part being where it was fitted: above zero it is more likely there than not.
    func score(_ f: Fit, _ k: Int, in look: Look) -> Float {
        let part = parts[k], shape = part.shape!, w = look.light == .flash ? Weights.flash : .room
        let t = look.scene.traits(f.view, shape, f.placement, evidence(part.color, look.light)).values, size = max(20, t[..<15].reduce(0, +))
        // However well the shape fits, another colour is another part.
        let faces = t[38...], contrary = (t[38] + t[39] + t[44] + t[45]) / max(1, faces.reduce(0, +))
        guard contrary < (look.light == .flash ? 0.5 : 0.66) else { return -9 }
        let sum = pow(60 / size, 0.25) * zip(w.traits, t).reduce(0) { $0 + $1.0 * $1.1 }
        let lean = simd_length(f.tilt) * 180 / .pi, leans: Float = lean > 0.05 || abs(f.rise) > 0.05 ? 1 : 0
        let more = [-leans, -leans * lean / 10, -leans * abs(f.rise) / 10, log(max(0.02, shape.poses[f.pose].chance)) / 2, log(Float(part.quantity)) / 2, log(size / 60), 1]
        return sum + zip(w.extra, more).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// All places where a part may lie, the best first, not yet compared with other parts.
    func sightings(_ k: Int, in look: Look, near cells: [Bool]? = nil, _ colors: Colors) -> [Sighting] {
        guard let shape = parts[k].shape else { return [] }
        let found = Array(look.scene.search(shape, evidence: evidence(parts[k].color, look.light), colors: map(parts[k].color, look, colors), near: cells).prefix(18))
        return Parallel.map(found.count) { Sighting(part: k, fit: found[$0], score: score(found[$0], k, in: look)) }.filter { $0.score > -8 }.sorted { $0.score > $1.score }
    }

    /// Where each colour may be, laid out for the scan.
    typealias Colors = Kept<Int, [UInt8]>
    private func map(_ color: Int, _ look: Look, _ kept: Colors) -> [UInt8] { kept[color, { look.scene.colorMap(self.evidence(color, look.light)) }] }

    // MARK: Other parts at the same place

    /// Colours that the pixels under a piece may just as well have.
    private func colors(like s: Sighting, in look: Look) -> [Int] {
        let v = s.fit.view, scene = look.scene, all = (0..<(v.width * v.height)).filter { v.triangles[$0] >= 0 && v.marks[$0] == 0 }
        let pixels = stride(from: 0, to: all.count, by: max(1, all.count / 300)).compactMap { i -> Int? in
            let q = SIMD2(Float(all[i] % v.width) + 0.5, Float(all[i] / v.width) + 0.5) + v.corner + scene.center
            guard q.x >= 0, q.y >= 0, Int(q.x) < scene.width, Int(q.y) < scene.height else { return nil }
            return Plastic.index(scene.table.colors[Int(q.y) * scene.width + Int(q.x)])
        }
        func fits(_ c: Int) -> Float { let e = evidence(c, look.light); return pixels.reduce(0) { $0 + max(-2.5, min(1, e[$1])) } / Float(max(1, pixels.count)) }
        let own = fits(parts[s.part].color)
        return Set(parts.map(\.color)).filter { $0 == parts[s.part].color || fits($0) > own - 0.4 }.sorted()
    }

    /// The best other parts at the place of `s`, best first.
    func rivals(of s: Sighting, in look: Look, _ kept: Colors) -> [Sighting] {
        let part = parts[s.part], shape = part.shape!, f = s.fit, own = shape.poses[f.pose], scene = look.scene
        let turn = f.placement.turn * own.turn.inverse, yaw = 2 * atan2(turn.imag.z, turn.real), angles = (0..<4).map { yaw + Float($0) * .pi / 2 }
        let at = scene.overhead(SIMD3(f.placement.at.x, f.placement.at.y, 0)) + scene.center, colors = colors(like: s, in: look)
        let others = parts.indices.filter { $0 != s.part && colors.contains(parts[$0].color) && parts[$0].shape != nil }
        for c in Set(others.map { parts[$0].color }) { _ = map(c, look, kept) }
        let least = (scene.scan(shape, colors: map(part.color, look, kept), around: at, reach: 12, angles: [yaw], poses: [f.pose], limit: 1).first?.score ?? 0.5) - 0.08
        let found = Parallel.map(others.count) { i -> Sighting? in
            let k = others[i], shape = parts[k].shape!, evidence = evidence(parts[k].color, look.light)
            // Much smaller ones never explain the whole outline. Longer ones may reach beyond it on either side.
            let poses = shape.poses.indices.filter { shape.poses[$0].size.x > 0.6 * own.size.x && shape.poses[$0].size.y > 0.75 * own.size.y }
            guard !poses.isEmpty else { return nil }
            let further = poses.map { abs(shape.poses[$0].size.x - own.size.x) }.max()!, reach = min(110, (further / 2 + 4) * SearchScene.density)
            let fits = scene.scan(shape, colors: map(parts[k].color, look, kept), around: at, reach: reach, angles: angles, poses: poses, limit: 4)
                .filter { $0.score > least }.compactMap { scene.fit(shape, $0, evidence: evidence) }.filter { $0.view.overlap(f.view) > 0.6 }
            return fits.max { $0.marks.total < $1.marks.total }.map { Sighting(part: k, fit: $0, score: score($0, k, in: look)) }
        }
        return Array(found.compactMap { $0 }.filter { $0.score > -8 }.sorted { $0.score > $1.score }.prefix(4))
    }

    /// The parts that explain best what lies at a pixel of the photo.
    public func identify(at pixel: SIMD2<Float>, in look: Look, count: Int = 6) -> [(id: Int, score: Float, outline: [SIMD2<Float>])] {
        let scene = look.scene, at = scene.turnedPoint(pixel), kept = Colors(), angles = (0..<72).map { Float($0) * .pi / 36 }
        let known = parts.indices.filter { parts[$0].shape != nil }
        for c in Set(known.map { parts[$0].color }) { _ = map(c, look, kept) }
        let found = Parallel.map(known.count) { i -> Sighting? in
            let k = known[i], shape = parts[k].shape!, evidence = evidence(parts[k].color, look.light)
            let fits = scene.scan(shape, colors: map(parts[k].color, look, kept), around: at, reach: min(90, shape.radius * SearchScene.density * 0.8), angles: angles, poses: Array(shape.poses.indices), limit: 6)
                .compactMap { scene.fit(shape, $0, evidence: evidence) }.filter { $0.view.covers(at - scene.center) }
            return fits.max { $0.marks.total < $1.marks.total }.map { Sighting(part: k, fit: $0, score: score($0, k, in: look)) }
        }
        return found.compactMap { $0 }.sorted { $0.score > $1.score }.prefix(count).map { (parts[$0.part].id, $0.score, find($0, id: 0, .maybe, [], in: look).outline) }
    }

    /// How a part lies at a pixel of the photo if somebody knows that it is there, whatever the search thinks of the place; nil if it cannot be
    /// made to fit at all.
    public func find(_ id: Int, at pixel: SIMD2<Float>, in look: Look) -> Find? {
        guard let k = parts.firstIndex(where: { $0.id == id }), let shape = parts[k].shape else { return nil }
        let scene = look.scene, at = scene.turnedPoint(pixel), evidence = evidence(parts[k].color, look.light)
        let spots = scene.scan(shape, colors: scene.colorMap(evidence), around: at, reach: min(90, shape.radius * SearchScene.density * 0.8), angles: (0..<72).map { Float($0) * .pi / 36 }, poses: Array(shape.poses.indices), limit: 12)
        let fits = Parallel.map(spots.count) { scene.fit(shape, spots[$0], evidence: evidence) }.compactMap { $0 }.filter { $0.view.covers(at - scene.center) }
        return fits.map { Sighting(part: k, fit: $0, score: score($0, k, in: look)) }.max { $0.score < $1.score }.map { find($0, id: 0, .sure, [], in: look) }
    }

    // MARK: Search

    /// The places where a part lies or may lie, best first. If `cells` of a `Glance` at the photo are given, only pieces that touch them matter.
    /// It ends early when `enough` places are sure, because most of the time goes into comparing each place with everything else that may lie there.
    public func find(_ id: Int, in look: Look, near cells: [Bool]? = nil, enough: Int = .max) -> [Find] {
        guard let k = parts.firstIndex(where: { $0.id == id }) else { return [] }
        guard parts[k].shape != nil else { return parts[k].isFlexible ? cables(k, in: look) : [] }
        let kept = Colors(), quantity = parts[k].quantity
        let all = sightings(k, in: look, near: cells, kept).filter { $0.score > -1 }.prefix(quantity + 4)
        var out: [Find] = [], sure = 0
        for s in all {
            // Weak guesses only help as long as there is nothing better.
            if sure >= enough || sure > 0 && s.score <= 0 { break }
            let rivals = rivals(of: s, in: look, kept), top = rivals.first?.score ?? -.infinity
            guard top < s.score + 0.8 else { continue }
            out.append(find(s, id: out.count, isSure(s, top, in: look) ? .sure : .maybe, rivals.filter { $0.score > s.score - 0.8 }.map { parts[$0.part].id }, in: look))
            if out.last?.certainty == .sure { sure += 1 }
        }
        let least: Float = sure > 0 ? 0 : out.contains { $0.score > -0.5 } ? -0.5 : -1
        return Array(out.filter { $0.certainty == .sure || $0.score > least }.prefix(quantity + 2))
    }

    /// Whether there is no reasonable doubt about a piece, given how well the best other part would do at its place.
    private func isSure(_ s: Sighting, _ rival: Float, in look: Look) -> Bool {
        if look.light == .flash { return s.score > 0.5 && rival < s.score - 0.25 || s.score > 0 && rival < s.score - 0.8 }
        // Room light has to be clearer about it, because the flash can still settle doubts. Without flash, dark grey looks black in a shadow, and
        // what colours look like that were never measured is anybody's guess.
        let color = parts[s.part].color, isInShadow = look.scene.table.light(at: s.fit.view.middle + look.scene.center) < 0.85
        return s.score > 0.5 && rival < s.score - 1.1 && !(isInShadow && color == 0) && !plastics[.room]!.isGuessed.contains(color)
    }

    /// Cables never look like their drawing, but they are long and thin, and hardly anything else of their colour is.
    private func cables(_ k: Int, in look: Look) -> [Find] {
        let scene = look.scene, evidence = evidence(parts[k].color, look.light), w = scene.width / 2, h = scene.height / 2, colors = scene.table.colors, millimetre = 2 / SearchScene.density
        var isPart = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { isPart[y * w + x] = evidence[Plastic.index(colors[2 * y * scene.width + 2 * x])] > 0 } }
        return Contour.around({ isPart[$1 * w + $0] }, width: w, height: h).filter { line in
            // From one end to the other, or as far as it shows, and how thick that makes it.
            let area = abs(Contour.area(line)) * millimetre * millimetre, middle = line.reduce(.zero, +) / Float(max(1, line.count))
            guard let end = line.max(by: { simd_distance($0, middle) < simd_distance($1, middle) }) else { return false }
            let length = line.map { simd_distance($0, end) }.max()! * millimetre
            return length > 60 && area / length < 5
        }.prefix(parts[k].quantity).enumerated().map { i, line in
            let outline = Contour.smooth(line).map { scene.photoPoint($0 * 2) }
            return Find(id: i, certainty: .sure, score: 1, outline: outline, middle: outline.reduce(.zero, +) / Float(max(1, outline.count)), rivals: [])
        }
    }

    private func find(_ s: Sighting, id: Int, _ certainty: Find.Certainty, _ rivals: [Int], in look: Look) -> Find {
        let v = s.fit.view, scene = look.scene
        let line = Contour.around({ v.triangles[$1 * v.width + $0] >= 0 }, width: v.width, height: v.height).first.map { Contour.smooth($0) } ?? []
        return Find(id: id, certainty: certainty, score: s.score, outline: line.map { scene.photoPoint($0 + v.corner + scene.center) }, middle: scene.photoPoint(v.middle + scene.center), rivals: rivals)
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
