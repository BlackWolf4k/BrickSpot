#if !RELEASE
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// Pictures for looking at what the search does, used by the command line tool only.
public enum Debug {
    public static func write(_ image: CGImage?, to url: URL) {
        guard let image, let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(target, image, nil)
        CGImageDestinationFinalize(target)
    }

    /// The scene with even light, and its brightness steps.
    public static func scene(_ s: TableScene, to folder: URL, name: String) {
        write(s.picture(220).image(), to: folder.appending(path: "\(name)_even.png"))
        write(Photo(width: s.width, height: s.height, pixels: (0..<(s.width * s.height)).map { let g = UInt8(max(0, min(255, (Float(s.colors[$0].w) + 3.7) / 4.1 * 255))); return SIMD4(g, g, g, 255) }).image(), to: folder.appending(path: "\(name)_tone.png"))
    }
}

extension TableScene {
    /// The table gets as light as `white`, up to 255.
    func picture(_ white: Float) -> Photo {
        Photo(width: width, height: height, pixels: (0..<(width * height)).map { let v = simd_clamp(color($0) * white, SIMD3(repeating: 0), SIMD3(repeating: 255)); return SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255) })
    }
}

extension Photo {
    mutating func mark(_ p: SIMD2<Float>, _ c: SIMD4<UInt8>, _ r: Int) {
        let x = Int(p.x), y = Int(p.y)
        for b in -r...r { for a in -r...r where x + a >= 0 && y + b >= 0 && x + a < width && y + b < height { pixels[(y + b) * width + x + a] = c } }
    }
}

extension Debug {
    /// One line per sighting, before anything is compared: "PLACE number x y share score pose".
    public static func places(_ finder: Finder, _ look: Look, _ id: Int, _ number: String) {
        guard let k = finder.parts.firstIndex(where: { $0.id == id }) else { return }
        for s in finder.sightings(k, in: look) {
            let q = look.scene.photoPoint(s.fit.view.middle + look.scene.center)
            print(String(format: "PLACE %@ %.0f %.0f %.3f %.3f %d", number, q.x, q.y, s.fit.marks.share, s.score, s.fit.pose))
        }
    }

    /// Where the time goes when a place is compared with other parts.
    public static func pace(_ finder: Finder, _ look: Look, _ id: Int) {
        let k = finder.parts.firstIndex { $0.id == id }!, start = Date(), all = finder.sightings(k, in: look)
        func ms(_ d: Date) -> Double { Date().timeIntervalSince(d) * 1000 }
        print(String(format: "%d sightings %.0f ms", all.count, ms(start)))
        for s in all.prefix(4) {
            let a = Date(), n = finder.rivals(of: s, .along, in: look).count, ta = ms(a), b = Date(), m = finder.rivals(of: s, .askew, in: look).count
            print(String(format: "  along %d rivals %.0f ms, askew %d rivals %.0f ms", n, ta, m, ms(b)))
        }
        let s = all[0], at = look.scene.overhead(SIMD3(s.fit.placement.at.x, s.fit.placement.at.y, 0)) + look.scene.center, angles = (0..<36).map { Float($0) * .pi / 18 }
        var patterns = 0.0, scans = 0.0, fits = 0.0, count = 0
        for p in finder.parts where p.shape != nil && p.color == finder.parts[k].color {
            let e = finder.evidence(p.color, in: look), poses = Array(p.shape!.poses.indices), a = Date()
            _ = look.scene.scan(p.shape!, colors: e.map, around: at, reach: 1, angles: angles, poses: poses, limit: 6); patterns += ms(a)
            let b = Date(), found = look.scene.scan(p.shape!, colors: e.map, around: at, reach: 80, angles: angles, poses: poses, limit: 6); scans += ms(b)
            let c = Date(); for g in found { _ = look.scene.fit(p.shape!, g, evidence: e) }; fits += ms(c); count += poses.count
        }
        print(String(format: "  one thread, %d ways to lie at 36 angles: drawing %.0f ms, scanning %.0f ms, fitting %.0f ms", count, patterns, scans - patterns, fits))
    }

    /// What each clue adds to the score of some parts at a place.
    public static func reasons(_ finder: Finder, _ look: Look, _ ids: [(id: Int, number: String)], at pixel: SIMD2<Float>) {
        let scene = look.scene, at = scene.turnedPoint(pixel)
        var isFirst = true
        for (id, number) in ids {
            guard let k = finder.parts.firstIndex(where: { $0.id == id }), let shape = finder.parts[k].shape else { continue }
            let evidence = finder.evidence(finder.parts[k].color, in: look)
            let here = scene.scan(shape, colors: evidence.map, around: at, reach: 40, angles: (0..<72).map { Float($0) * .pi / 36 }, poses: Array(shape.poses.indices), limit: 24)
            let all = here.compactMap { g in scene.fit(shape, g, evidence: evidence) }.filter { simd_distance($0.view.middle + scene.center, at) < 9 * SearchScene.density }.map { finder.polished(Sighting(part: k, fit: $0, score: finder.score($0, k, in: look)), in: look) }
            guard let s = all.max(by: { $0.score < $1.score }) else { print("  \(number) no fit"); continue }
            let r = finder.reasons(s.fit, k, in: look)
            if isFirst { print("  " + "".padding(toLength: 30, withPad: " ", startingAt: 0) + "score pose share" + r.map { String(repeating: " ", count: max(1, 12 - $0.name.count)) + $0.name }.joined()); isFirst = false }
            print("  " + "\(number) \(shape.title)".padding(toLength: 30, withPad: " ", startingAt: 0) + String(format: "%5.2f  %d   %.2f", s.score, s.fit.pose, s.fit.marks.share) + r.map { r in let v = r.most == r.points || r.most == 0 ? String(format: "%.2f", r.points) : String(format: "%.2f/%.2f", r.points, r.most); return String(repeating: " ", count: max(1, 12 - v.count)) + v }.joined())
        }
    }

    /// Why a part known to lie at a place is not found there: how well its best guesses there match, compared with the guesses all over the table.
    public static func why(_ finder: Finder, _ look: Look, _ id: Int, _ number: String, at pixel: SIMD2<Float>) {
        guard let k = finder.parts.firstIndex(where: { $0.id == id }), let shape = finder.parts[k].shape else { return }
        let scene = look.scene, at = scene.turnedPoint(pixel), evidence = finder.evidence(finder.parts[k].color, in: look), colors = evidence.map
        let all = scene.scan(shape, colors: colors, limit: 240), last = all.last?.score ?? 0
        let here = scene.scan(shape, colors: colors, around: at, reach: 40, angles: (0..<72).map { Float($0) * .pi / 36 }, poses: Array(shape.poses.indices), limit: 12)
        let fits = here.compactMap { g in scene.fit(shape, g, evidence: evidence).map { (g, $0) } }.filter { simd_distance($0.1.view.middle + scene.center, at) < 30 * SearchScene.density * scene.camera.distance / scene.camera.focal }
        print(String(format: "WHY %@ at %.0f,%.0f: %d guesses from %.2f down to %.2f", number, pixel.x, pixel.y, all.count, all.first?.score ?? 0, last))
        for (g, f) in fits.sorted(by: { $0.1.marks.total > $1.1.marks.total }).prefix(3) {
            print(String(format: "    guess %.2f pose %d | outline %.2f inner %.2f colour %.2f stray %.2f share %.2f | tilt %.0f rise %.1f | score %.2f", g.score, f.pose, f.marks.outline, f.marks.inner, f.marks.color, f.marks.stray, f.marks.share, simd_length(f.tilt) * 180 / .pi, f.rise, finder.score(f, k, in: look)))
        }
        if fits.isEmpty { print("    no fit at all") }
        // What the search makes of the place, and what else it thinks may lie there.
        guard let s = finder.sightings(k, in: look).first(where: { simd_distance($0.fit.view.middle + scene.center, at) < 8 * SearchScene.density }).map({ finder.polished($0, in: look) }) else { return print("    not seen by the search") }
        func tell(_ s: Sighting, _ name: String) { print(String(format: "    %@ %@: score %.2f total %.1f pose %d outline %.2f inner %.2f colour %.2f stray %.2f tilt %.0f rise %.1f", name, finder.parts[s.part].shape!.title, s.score, s.fit.marks.total, s.fit.pose, s.fit.marks.outline, s.fit.marks.inner, s.fit.marks.color, s.fit.marks.stray, simd_length(s.fit.tilt) * 180 / .pi, s.fit.rise)) }
        tell(s, "seen as")
        for r in finder.rivals(of: s, .along, in: look).prefix(5) { tell(r, "or along") }
        for r in finder.rivals(of: s, .askew, in: look).prefix(3) { tell(r, "or askew") }
    }

    /// A place where a part seems to lie, or what else may lie there.
    public struct Candidate {
        /// Position in the kit.
        public let part: Int
        /// In pixels of the photo.
        public let middle: SIMD2<Float>, outline: [SIMD2<Float>]
        public let score: Float
        /// Degrees that it leans, millimetres that it is raised, and how likely it comes to lie on this side.
        public let tilt: Float, rise: Float, chance: Float
        /// Everything that speaks for and against it.
        public let traits: [Float]
    }

    /// Every sighting of a part, first in its list, followed by the other parts that may lie there: what the weights are learned from.
    public static func candidates(_ finder: Finder, _ look: Look, _ id: Int) -> [[Candidate]] {
        guard let k = finder.parts.firstIndex(where: { $0.id == id }), finder.parts[k].shape != nil else { return [] }
        let scene = look.scene, table = finder.evidence(nil, in: look)
        func candidate(_ s: Sighting) -> Candidate {
            let f = s.fit, v = f.view, shape = finder.parts[s.part].shape!
            let rim = Contour.around({ v.triangles[$1 * v.width + $0] >= 0 }, width: v.width, height: v.height).first ?? []
            return Candidate(part: s.part, middle: scene.photoPoint(v.middle + scene.center), outline: stride(from: 0, to: rim.count, by: max(1, rim.count / 40)).map { scene.photoPoint(rim[$0] + v.corner + scene.center) },
                             score: s.score, tilt: simd_length(f.tilt) * 180 / .pi, rise: f.rise, chance: shape.poses[f.pose].chance,
                             traits: scene.traits(v, shape, f.placement, finder.evidence(finder.parts[s.part].color, in: look), table: table).values)
        }
        return finder.sightings(k, in: look).enumerated().map { i, found in
            let s = found.score > -3.5 && i < 30 ? finder.polished(found, in: look) : found
            guard s.score > -2.2, i < 30 else { return [candidate(s)] }
            return ([s] + finder.rivals(of: s, .along, in: look).prefix(6) + finder.rivals(of: s, .askew, in: look).prefix(6) + finder.larger(than: s, in: look)).map(candidate)
        }
    }
}

extension Finder {
    /// Shows how well the camera can be measured.
    public func examine(_ photo: Photo, isFlash: Bool) {
        guard let studs = Calibration(TableScene(photo), focal: TableCamera.focal(width: photo.width, height: photo.height))?.camera else { return print("no studs") }
        func show(_ title: String, _ c: TableCamera, _ more: String = "") { print(String(format: "  %@ %.1f mm (%.4f %.4f)", title, c.distance, c.up.x, c.up.y), more) }
        show("studs", studs)
        for (outline, share) in [(0.7, 0.5), (0.6, 0.42)] as [(Float, Float)] {
            let start = Date()
            guard let m = measure(photo, isFlash, from: studs, outline: outline, share: share, most: 40) else { continue }
            show("pieces", m.camera, String(format: "offset %.2f px, %d of %d, fit %.2f, %.1f s", m.adjustment.offset, m.anchors, m.found, m.adjustment.fits.reduce(0, +) / Float(max(1, m.adjustment.fits.count)), Date().timeIntervalSince(start)))
        }
    }
}

extension TableScene {
    /// Average colour of a few pixels, relative to the table.
    public func color(around x: Int, _ y: Int) -> SIMD3<Float> {
        var sum = SIMD3<Float>.zero
        for b in -1...1 { for a in -1...1 { sum += color((y + b) * width + x + a) } }
        return sum / 9
    }
}

extension Debug {
    /// Draws a part from above, in every way it can lie.
    public static func shape(_ s: Shape, scale: Float, to url: URL) {
        let camera = Overhead(focal: scale * 300, distance: 300)
        let views = s.poses.compactMap { p in PieceView(s, Placement(turn: p.turn, at: SIMD3(0, 0, p.height)), camera).map { (p, $0) } }
        let w = views.map(\.1.width).reduce(0) { $0 + $1 + 10 }, h = views.map(\.1.height).max() ?? 1
        var out = Photo(width: max(1, w), height: h, pixels: .init(repeating: SIMD4(235, 235, 235, 255), count: max(1, w) * h)), left = 0
        let light = simd_normalize(SIMD3<Float>(-0.45, 0.6, 1))
        for (p, v) in views {
            let m = simd_float3x3(p.turn)
            for y in 0..<v.height { for x in 0..<v.width {
                let i = y * v.width + x, t = v.triangles[i]
                guard t >= 0 else { continue }
                var n = m * s.normals[Int(t)]
                if n.z < 0 { n = -n }
                let g = v.marks[i] == 0 ? UInt8(60 + 150 * max(0, simd_dot(n, light))) : 20
                out.pixels[y * out.width + left + x] = SIMD4(g, g, g, 255)
            } }
            left += v.width + 10
        }
        write(out.image(), to: url)
    }
}

extension Finder {
    /// Pixels of a piece that lies at a known place, relative to the table, in two looks from the same place, for learning how its colour looks:
    /// of level faces and of others.
    public func pixels(of id: Int, at pixel: SIMD2<Float>, in look: Look, _ second: Look) -> (level: [(SIMD3<Float>, SIMD3<Float>)], other: [(SIMD3<Float>, SIMD3<Float>)], miss: Float)? {
        guard let k = parts.firstIndex(where: { $0.id == id }), let shape = parts[k].shape else { return nil }
        let scene = look.scene, at = scene.turnedPoint(pixel), none = Evidence(values: Field([Int8](repeating: 0, count: scene.width * scene.height)), map: Field([UInt8]()), ofTable: 0)
        let spots = scene.scan(shape, colors: evidence(parts[k].color, in: look).map, around: at, reach: 40, angles: (0..<72).map { Float($0) * .pi / 36 }, poses: Array(shape.poses.indices), limit: 16)
        let fits = Parallel.map(spots.count) { scene.fit(shape, spots[$0], evidence: none) }.compactMap { $0 }.filter { simd_distance($0.view.middle + scene.center, at) < 22 }
        guard let f = fits.max(by: { $0.marks.outline + $0.marks.inner * 0.5 < $1.marks.outline + $1.marks.inner * 0.5 }) else { return nil }
        let v = f.view, turn = simd_float3x3(f.placement.turn), w = v.width
        var level: [(SIMD3<Float>, SIMD3<Float>)] = [], other = level
        for y in 5..<max(6, v.height - 5) { for x in 5..<max(6, w - 5) {
            let i = y * w + x
            guard v.triangles[i] >= 0, (-4...4).allSatisfy({ d in v.triangles[i + d] >= 0 && v.triangles[i + d * w] >= 0 && v.marks[i + d / 2] == 0 && v.marks[i + d / 2 * w] == 0 }) else { continue }
            let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) + v.corner + scene.center
            guard q.x >= 0, q.y >= 0, Int(q.x) < scene.width, Int(q.y) < scene.height else { continue }
            let j = Int(q.y) * scene.width + Int(q.x), c = (scene.table.color(j), second.scene.table.color(j))
            if abs((turn * shape.normals[Int(v.triangles[i])]).z) > 0.8 { level.append(c) } else { other.append(c) }
        } }
        return (level, other, 1 - f.marks.outline)
    }
}

extension Finder {
    /// The evenly coloured areas that sharp edges enclose: size, colour next to the table, and the most likely colours in the light as measured.
    public func areas(in photo: Photo, isFlash: Bool) -> [(size: Int, color: SIMD3<Float>, best: Int)] {
        let l = light(in: photo, isFlash: isFlash), s = plastics[isFlash ? .flash : .room]!.swatches(in: l)
        return ColorAreas(photo).areas.map { a in (Int(a.size), SIMD3(exp2(a.tone.x), exp2(a.tone.y), exp2(a.tone.z)) - 0.08, s.max { $0.swatch.chance(a.tone) < $1.swatch.chance(a.tone) }?.color ?? -1) }
    }
}

extension Finder {
    /// What each kind of clue adds to a score, and the most it could add.
    func reasons(_ f: Fit, _ k: Int, in look: Look) -> [(name: String, points: Float, most: Float)] {
        let part = parts[k], shape = part.shape!, w = Weights.learned(look.source, isClear: shape.isClear)
        let t = look.scene.traits(f.view, shape, f.placement, evidence(part.color, in: look), table: evidence(nil, in: look)).values, size = max(20, t[..<15].reduce(0, +)), scale = pow(60 / size, 0.25)
        func group(_ name: String, _ r: Range<Int>) -> (name: String, points: Float, most: Float) {
            (name, scale * r.reduce(0) { $0 + t[$1] * ($1 < w.traits.count ? w.traits[$1] : 0) }, scale * r.reduce(0) { $0 + t[$1] } * r.map { $0 < w.traits.count ? w.traits[$0] : 0 }.max()!)
        }
        let lean = simd_length(f.tilt) * 180 / .pi, leans: Float = lean > 0.05 || abs(f.rise) > 0.05 ? 1 : 0
        let more = [-leans, -leans * lean / 10, -leans * abs(f.rise) / 10, log(max(0.02, shape.poses[f.pose].chance)) / 2, log(Float(part.quantity)) / 2, log(size / 60), 1]
        var out = [group("rim/table", 0..<5), group("rim/same", 5..<10), group("rim/other", 10..<15), group("faint", 15..<20), group("strong", 20..<25), group("studs", 25..<30), group("dents", 30..<35), group("stray", 35..<38), group("level", 38..<44), group("sides", 44..<50), group("bare", 50..<52), group("missing", 52..<54)]
        out.append(("lean", zip(w.extra[..<3], more[..<3]).reduce(0) { $0 + $1.0 * $1.1 }, 0))
        for (i, n) in [(3, "pose"), (4, "number"), (5, "size"), (6, "constant")] { out.append((n, w.extra[i] * more[i], i == 3 ? 0 : w.extra[i] * more[i])) }
        return out
    }
}
#endif
