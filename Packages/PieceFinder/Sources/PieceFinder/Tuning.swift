import Foundation
import simd

/// A piece that was found, to measure the camera by.
struct Anchor: Sendable {
    let shape: Shape
    let pose: Int
    /// Where its middle appears in the turned picture, counted from below the camera, and how far it is turned.
    var at: SIMD2<Float>, yaw: Float
}

extension SearchScene {
    /// A camera a little different from the assumed one: its distance, and the tilt of the table (radians around x and y).
    struct Trial: Sendable { var distance: Float, lean: SIMD2<Float> }

    /// What came out of measuring the camera and all anchors at once.
    struct Adjustment: Sendable {
        var trial: Trial
        /// How many pixels farther out the lines of the photo run than those of the drawn pieces.
        var offset: Float
        /// For each anchor: its share of outline that fits, and the distance it would like best.
        var fits: [Float], distances: [Float]
    }

    /// Solves for the camera and for the places of all anchors together, so that their outlines meet the lines of the photo as closely as possible.
    /// The fewer anchors there are, the more it relies on what was assumed, unless that is only a guess.
    func adjusted(_ anchors: [Anchor], from start: Trial, isGuess: Bool = false, rounds: Int = 6) -> Adjustment? {
        struct State { var spot: SIMD2<Float>, yaw: Float }
        /// Sums for one anchor: about the camera (distance in percent, lean in hundredths, offset), about its own place, and between the two.
        struct Sums { var a = [Double](repeating: 0, count: 16), g = [Double](repeating: 0, count: 4), c = [Double](repeating: 0, count: 12), h = [Double](repeating: 0, count: 9), b = [Double](repeating: 0, count: 3), good: Float = 0, all: Float = 0 }
        var trial = start, offset: Float = 0
        var states = anchors.map { a in State(spot: SIMD2(a.at.x, -a.at.y) * ((trial.distance - a.shape.poses[a.pose].height) / overhead.focal), yaw: a.yaw) }
        var sums: [Sums] = []
        func inverse(_ h: [Double]) -> simd_double3x3 { simd_double3x3(rows: [SIMD3(h[0], h[1], h[2]), SIMD3(h[3], h[4], h[5]), SIMD3(h[6], h[7], h[8])]).inverse }
        for round in 0...rounds {
            let camera = Overhead(focal: overhead.focal, distance: trial.distance), size = simd_length(trial.lean), now = states, shift = offset
            let lean = size > 1e-6 ? simd_quatf(angle: size, axis: SIMD3(trial.lean.x, trial.lean.y, 0) / size) : simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
            let ex = lean.act(SIMD3(1, 0, 0)), ey = lean.act(SIMD3(0, 1, 0)), ez = lean.act(SIMD3(0, 0, 1))
            let reach = round == 0 ? 7 : round == 1 ? 5 : 3, soft: Float = round < 2 ? 4 : 2
            sums = Parallel.map(anchors.count) { i in
                let pose = anchors[i].shape.poses[anchors[i].pose], s = now[i], at = lean.act(SIMD3(s.spot.x, s.spot.y, pose.height))
                var out = Sums()
                guard let v = PieceView(anchors[i].shape, Placement(turn: lean * simd_quatf(angle: s.yaw, axis: SIMD3(0, 0, 1)) * pose.turn, at: at), camera) else { return out }
                for p in v.outline {
                    out.all += p.length
                    let place = camera.place(p.at, height: p.height), m = line(near: p.at + center, p.normal, reach: reach)
                    guard m.clarity > 0 else { continue }
                    let r = m.distance - shift
                    if abs(r) < 0.8 { out.good += p.length * min(1, m.clarity / 0.6) }
                    let near = r / soft
                    guard abs(near) < 1 else { continue }
                    let w = Double(m.clarity * p.length * (1 - near * near) * (1 - near * near)), zoom = camera.focal / (camera.distance - place.z)
                    func along(_ d: SIMD3<Float>) -> Double { Double(simd_dot(p.normal, SIMD2(d.x, -d.y) * zoom + p.at / (camera.distance - place.z) * d.z)) }
                    let j = [Double(-simd_dot(p.normal, p.at) / (camera.distance - place.z) * camera.distance / 100), along(SIMD3(0, -place.z, place.y)) / 100, along(SIMD3(place.z, 0, -place.x)) / 100, 1]
                    let k = [along(ex), along(ey), along(simd_cross(ez, place - at)) / 10], d = Double(m.distance)
                    let e = d - Double(shift)
                    for y in 0..<4 { out.g[y] += w * j[y] * e; for x in 0..<4 { out.a[y * 4 + x] += w * j[y] * j[x] }; for x in 0..<3 { out.c[y * 3 + x] += w * j[y] * k[x] } }
                    for y in 0..<3 { out.b[y] += w * k[y] * e; for x in 0..<3 { out.h[y * 3 + x] += w * k[y] * k[x] } }
                }
                for y in 0..<3 { out.h[y * 4] += 0.01 }
                return out
            }
            guard round < rounds else { break }
            // Without the places of the anchors, which follow from the camera.
            var a = [Double](repeating: 0, count: 16), g = [Double](repeating: 0, count: 4)
            for s in sums {
                let h = inverse(s.h), b = h * SIMD3(s.b[0], s.b[1], s.b[2])
                for y in 0..<4 {
                    let cy = SIMD3(s.c[y * 3], s.c[y * 3 + 1], s.c[y * 3 + 2]), t = h * cy
                    g[y] += s.g[y] - simd_dot(cy, b)
                    for x in 0..<4 { a[y * 4 + x] += s.a[y * 4 + x] - simd_dot(t, SIMD3(s.c[x * 3], s.c[x * 3 + 1], s.c[x * 3 + 2])) }
                }
            }
            // The assumed camera is good to about 0.5 percent and 0.01 radians, a guess to 3 percent and 0.02 radians, and bricks do not vary in
            // size by more than 0.3 pixels.
            let hold: [Double] = isGuess ? [2, 5, 5, 160] : [60, 15, 15, 160], drift = [Double(log(start.distance / trial.distance)) * 100, Double(start.lean.x - trial.lean.x) * 100, Double(start.lean.y - trial.lean.y) * 100, -Double(offset)]
            for y in 0..<4 { a[y * 5] += hold[y]; g[y] += hold[y] * drift[y] }
            let m = simd_double4x4(rows: (0..<4).map { SIMD4(a[$0 * 4], a[$0 * 4 + 1], a[$0 * 4 + 2], a[$0 * 4 + 3]) }), d = m.inverse * SIMD4(g[0], g[1], g[2], g[3])
            guard d.x.isFinite, d.y.isFinite, d.z.isFinite, d.w.isFinite else { return nil }
            for (i, s) in sums.enumerated() {
                var b = SIMD3(s.b[0], s.b[1], s.b[2])
                for y in 0..<4 { b -= SIMD3(s.c[y * 3], s.c[y * 3 + 1], s.c[y * 3 + 2]) * d[y] }
                let t = inverse(s.h) * b
                states[i].spot += SIMD2(Float(t.x), Float(t.y)); states[i].yaw += Float(t.z) / 10
            }
            trial.distance *= 1 + max(-0.05, min(0.05, Float(d.x) / 100))
            trial.lean += SIMD2(Float(d.y), Float(d.z)) / 100
            offset += max(-1, min(1, Float(d.w)))
        }
        let wishes = sums.map { s -> Float in
            let h = inverse(s.h), c = SIMD3(s.c[0], s.c[1], s.c[2]), a = s.a[0] - simd_dot(c, h * c)
            return a > 1e-6 ? trial.distance * (1 + Float((s.g[0] - simd_dot(c, h * SIMD3(s.b[0], s.b[1], s.b[2]))) / a) / 100) : trial.distance
        }
        return Adjustment(trial: trial, offset: offset, fits: sums.map { $0.good / max(1, $0.all) }, distances: wishes)
    }

    /// The camera as it really stands, given what was found out in the turned picture.
    func camera(for t: Trial) -> TableCamera {
        // The table's upward direction in the turned picture (x right, y down, z ahead), then as the real camera sees it.
        let size = simd_length(t.lean), lean = size > 1e-6 ? simd_quatf(angle: size, axis: SIMD3(t.lean.x, t.lean.y, 0) / size) : simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        let up = lean.act(SIMD3<Float>(0, 0, 1))
        return TableCamera(focal: camera.focal, center: camera.center, up: simd_normalize(camera.straighten.inverse.act(SIMD3(up.x, -up.y, -up.z))), distance: t.distance * lean.act(SIMD3(0, 0, 1)).z)
    }
}

extension SearchScene {
    /// Pieces that are surely where they were found, to measure the camera by.
    func anchors(_ fits: [(shape: Shape, fit: Fit)]) -> [Anchor] {
        fits.map { shape, f in
            // The turn around the vertical axis that is left after lying down on that side.
            let turn = f.placement.turn * shape.poses[f.pose].turn.inverse
            return Anchor(shape: shape, pose: f.pose, at: overhead(f.placement.at), yaw: 2 * atan2(turn.imag.z, turn.real))
        }
    }
}

/// How the camera stands above the table, as far as one picture tells.
public struct Survey: Sendable, Equatable {
    public let camera: TableCamera
    /// Whether enough pieces agree on it. Otherwise it is only the best guess, or still what was known before.
    public let isSure: Bool
}

extension Finder {
    /// Parts to measure the camera by, the best first: those that were `seen` on the table, those `expected` there that are large enough and mostly
    /// lie in the same way, and common flat ones.
    private func rulers(_ seen: Set<Int>, _ expected: Set<Int>?) -> [Int] {
        func isFlat(_ s: Shape) -> Bool {
            guard let p = s.poses.min(by: { $0.height < $1.height }) else { return false }
            return p.height < 2.5 && p.size.y > 7 && p.size.x > 22 && p.size.x < 52
        }
        func isSteady(_ s: Shape) -> Bool {
            guard !s.isClear, let p = s.poses.max(by: { $0.chance < $1.chance }) else { return false }
            return p.chance > 0.4 && p.size.x > 14 && p.size.x < 52
        }
        func isExpected(_ k: Int) -> Bool { expected?.contains(parts[k].id) == true }
        func rank(_ k: Int) -> Int { parts[k].quantity + (isExpected(k) ? 1000 : 0) + (seen.contains(k) ? 1000 : 0) }
        return parts.indices.filter { k in parts[k].shape.map { isFlat($0) || (isExpected(k) || seen.contains(k)) && isSteady($0) } ?? false }.sorted { rank($0) > rank($1) }
    }

    /// Pieces that are surely there, even when the camera is not quite where it was assumed to be. Shadows blur some of the edges in room light.
    func anchors(in look: Look, seen: Set<Int> = [], expected: Set<Int>? = nil, most: Int = 32) -> [Anchor] {
        var found: [(shape: Shape, fit: Fit)] = []
        let share: Float = look.source == .flash ? 0.5 : 0.42, outline: Float = look.source == .flash ? 0.7 : 0.6
        for k in rulers(seen, expected).prefix(16) {
            let shape = parts[k].shape!
            // Only those that are easy to see are wanted, not every last one.
            for f in look.scene.search(shape, evidence: evidence(parts[k].color, in: look), tries: 100).apart(0.35) where f.marks.share > share && f.marks.outline > outline && !found.contains(where: { $0.fit.view.overlap(f.view) > 0.2 }) { found.append((shape, f)) }
            if found.count >= most { break }
        }
        return look.scene.anchors(found)
    }

    /// Finds out from the picture alone how the camera stands above the table. Pieces that lie on their own tell by their real size from how far
    /// away they are seen, and all the others, with every edge in view, how it is exactly. What is `known` from before is only one more height to
    /// try; if it fits well and a quick check is enough, that is all. If another picture of the same table has just told it (`isTrusted`), only the
    /// exact values are missing. Takes about a second, or a third of that. Nothing when there is not enough to go by.
    public func survey(_ photo: Photo, isFlash: Bool, focal: Float? = nil, known: TableCamera? = nil, isTrusted: Bool = false, isQuick: Bool = false, expected: Set<Int>? = nil) -> Survey? {
        /// How it is exactly, starting from there, and how well all the pieces fit then that this was measured by.
        func measured(from s: Standing) -> (camera: TableCamera, fit: Float) {
            let m = measure(photo, isFlash, from: s.camera, seen: s.seen, expected: expected)
            return (m.camera, m.adjustment.fits.reduce(0) { $0 + max(0, $1 - 0.5) })
        }
        /// Whether two of them are the same, as far as one can tell.
        func isSame(_ a: TableCamera, _ b: TableCamera) -> Bool { abs(a.distance / b.distance - 1) < 0.025 && simd_distance(a.up, b.up) < 0.04 }
        // Below the first, a few pieces may only fit by chance. The others are what a right height reaches almost always.
        let least: Float = 0.4, clear: Float = 0.6, exact: Float = 2.5
        if isTrusted, let known {
            let m = measured(from: Standing(camera: known, fit: 0, seen: []))
            if m.fit > exact, isSame(m.camera, known) { return Survey(camera: m.camera, isSure: true) }
        }
        let focal = focal ?? known?.focal ?? TableCamera.focal(width: photo.width, height: photo.height), votes = votes(in: photo, isFlash: isFlash, focal: focal)
        let heights = heights(by: votes, expected: expected), old = known.map { standing(votes, in: photo, from: $0) }
        /// Whether the picture says the same as what was known. Coming out somewhere else from there does not speak for it.
        let isConfirmed = if let known, let old { isSame(old.camera, known) } else { false }
        if isQuick, let known, let old, isConfirmed, old.fit > 1, let first = heights.first, abs(first / known.distance - 1) < 0.04 { return Survey(camera: known, isSure: true) }
        let straight = TableCamera(focal: focal, center: SIMD2(Float(photo.width), Float(photo.height)) / 2, distance: 1)
        // A camera is seldom moved, so there has to be a good reason to believe that it was.
        var tried = old.map { [(standing: $0, weight: isConfirmed ? $0.fit * 1.25 + 0.3 : $0.fit)] } ?? []
        for d in heights {
            var c = straight
            c.distance = d
            let s = standing(votes, in: photo, from: c)
            tried.append((s, s.fit))
        }
        guard let best = tried.max(by: { $0.weight < $1.weight }), best.standing.fit > least else {
            // In a heap nothing lies on its own, but studs always have the same size and distance.
            if let studs = Calibration(TableScene(photo), focal: focal), studs.isClear { return Survey(camera: measured(from: Standing(camera: studs.camera, fit: 0, seen: [])).camera, isSure: true) }
            return known.map { measured(from: Standing(camera: $0, fit: 0, seen: [])) }.map { Survey(camera: $0.camera, isSure: $0.fit > exact) }
        }
        let first = measured(from: best.standing), rival = tried.filter { abs($0.standing.camera.distance / best.standing.camera.distance - 1) > 0.02 }.max { $0.weight < $1.weight }
        guard let rival, best.weight < 2 * rival.weight else { return Survey(camera: first.camera, isSure: best.standing.fit > clear || first.fit > exact) }
        // Another height fits almost as well. All pieces together tell the two apart, if there are enough of them.
        let second = measured(from: rival.standing), a = best.weight + first.fit, b = rival.weight + second.fit
        return Survey(camera: a >= b ? first.camera : second.camera, isSure: max(first.fit, second.fit) > exact && max(a, b) > 1.5 * min(a, b) || abs(first.camera.distance / second.camera.distance - 1) < 0.01)
    }

    /// Measures the camera by pieces that lie flat on the table.
    func measure(_ photo: Photo, _ isFlash: Bool, from start: TableCamera, seen: Set<Int> = [], expected: Set<Int>? = nil) -> (camera: TableCamera, anchors: Int, found: Int, adjustment: SearchScene.Adjustment) {
        let look = Look(photo, isFlash: isFlash, camera: start), scene = look.scene
        var found = anchors(in: look, seen: seen, expected: expected)
        let count = found.count, assumed = SearchScene.Trial(distance: scene.overhead.distance, lean: .zero)
        guard count >= 4, var a = scene.adjusted(found, from: assumed, isGuess: true) else { return (start, 0, count, .init(trial: assumed, offset: 0, fits: [], distances: [])) }
        // Some lie on others or were taken for something else.
        for _ in 0..<3 {
            let good = found.indices.filter { a.fits[$0] > 0.55 && abs(a.distances[$0] / a.trial.distance - 1) < 0.015 }
            guard good.count >= 4, good.count < found.count else { break }
            found = good.map { found[$0] }
            a = scene.adjusted(found, from: assumed, isGuess: true) ?? a
        }
        return (scene.camera(for: a.trial), found.count, count, a)
    }
}
