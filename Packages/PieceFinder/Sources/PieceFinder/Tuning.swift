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
    /// The fewer anchors there are, the more it relies on what was assumed.
    func adjusted(_ anchors: [Anchor], from start: Trial, rounds: Int = 6) -> Adjustment? {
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
            // The assumed camera is good to about 0.5 percent and 0.01 radians, and bricks do not vary in size by more than 0.3 pixels.
            let hold: [Double] = [60, 15, 15, 160], drift = [Double(log(start.distance / trial.distance)) * 100, Double(start.lean.x - trial.lean.x) * 100, Double(start.lean.y - trial.lean.y) * 100, -Double(offset)]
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

extension Finder {
    /// Common, large and flat parts are the best to measure by, above all those that are `expected` on the table.
    private func rulers(_ expected: Set<Int>?) -> [Int] {
        func rank(_ k: Int) -> Int { parts[k].quantity + (expected?.contains(parts[k].id) == true ? 1000 : 0) }
        return parts.indices.filter { k in
            guard let p = parts[k].shape?.poses.min(by: { $0.height < $1.height }) else { return false }
            return p.height < 2.5 && p.size.y > 7 && p.size.x > 22 && p.size.x < 52
        }.sorted { rank($0) > rank($1) }
    }

    /// Pieces that are surely there, even when the camera is not quite where it was assumed to be.
    func anchors(in look: Look, share: Float, outline: Float = 0.7, most: Int, expected: Set<Int>? = nil) -> [Anchor] {
        var found: [(shape: Shape, fit: Fit)] = []
        for k in rulers(expected).prefix(16) {
            let shape = parts[k].shape!
            for f in look.scene.search(shape, evidence: evidence(parts[k].color, in: look)).apart(0.35) where f.marks.share > share && f.marks.outline > outline && !found.contains(where: { $0.fit.view.overlap(f.view) > 0.2 }) { found.append((shape, f)) }
            if found.count >= most { break }
        }
        return look.scene.anchors(found)
    }

    /// Finds out how the camera stands above the table. The studs in the picture, or what is `known` from before, give a rough idea; pieces that
    /// lie flat, with all their edges in view, a precise one. Takes two or three seconds. Nothing when there is not enough to go by.
    public func survey(_ photo: Photo, isFlash: Bool, focal: Float? = nil, known: TableCamera? = nil, expected: Set<Int>? = nil) -> TableCamera? {
        let studs = Calibration(TableScene(photo), focal: focal ?? known?.focal ?? TableCamera.focal(width: photo.width, height: photo.height))
        // Shadows blur some of the edges in room light.
        func measured(_ start: TableCamera) -> (camera: TableCamera, anchors: Int, support: Float) {
            let m = measure(photo, isFlash, from: start, outline: isFlash ? 0.7 : 0.6, share: isFlash ? 0.5 : 0.42, expected: expected)
            return (m.camera, m.anchors, m.adjustment.fits.reduce(0, +))
        }
        guard let known else {
            guard let studs else { return nil }
            let new = measured(studs.camera)
            return studs.isLikely || new.anchors > 0 ? new.camera : nil
        }
        // Many measurements are better than one, as long as nobody has moved the camera.
        guard let studs, abs(studs.camera.distance / known.distance - 1) > 0.02 || simd_distance(studs.camera.up, known.up) > 0.03 else { return measured(known).camera }
        let new = measured(studs.camera)
        if studs.isClear { return new.camera }
        // Where hardly any stud can be seen, the pieces tell whether the camera has been moved.
        let old = measured(known), isMoved = new.anchors + old.anchors > 0 ? new.support > old.support * 1.25 : studs.isLikely
        return isMoved ? new.camera : old.camera
    }

    /// Measures the camera by pieces that lie flat on the table.
    func measure(_ photo: Photo, _ isFlash: Bool, from start: TableCamera, outline: Float, share: Float, most: Int = 32, expected: Set<Int>? = nil) -> (camera: TableCamera, anchors: Int, found: Int, adjustment: SearchScene.Adjustment) {
        let look = Look(photo, isFlash: isFlash, camera: start), scene = look.scene
        var found = anchors(in: look, share: share, outline: outline, most: most, expected: expected)
        let count = found.count, assumed = SearchScene.Trial(distance: scene.overhead.distance, lean: .zero)
        guard count >= 4, var a = scene.adjusted(found, from: assumed) else { return (start, 0, count, .init(trial: assumed, offset: 0, fits: [], distances: [])) }
        // Some lie on others or were taken for something else.
        for _ in 0..<3 {
            let good = found.indices.filter { a.fits[$0] > 0.55 && abs(a.distances[$0] / a.trial.distance - 1) < 0.015 }
            guard good.count >= 4, good.count < found.count else { break }
            found = good.map { found[$0] }
            a = scene.adjusted(found, from: assumed) ?? a
        }
        return (scene.camera(for: a.trial), found.count, count, a)
    }
}
