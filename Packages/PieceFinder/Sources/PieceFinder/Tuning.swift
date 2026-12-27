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

    /// How closely the outlines of pieces lying flat on the table follow the lines of the photo. Between 0 and 1.
    func closeness(_ anchors: [Anchor], _ trial: Trial) -> [Float] {
        let camera = Overhead(focal: overhead.focal, distance: trial.distance), size = simd_length(trial.lean)
        let lean = size > 1e-6 ? simd_quatf(angle: size, axis: SIMD3(trial.lean.x, trial.lean.y, 0) / size) : simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        return Parallel.map(anchors.count) { k in
            let anchor = anchors[k], pose = anchor.shape.poses[anchor.pose]
            // On the table below its middle, in the table's own coordinates.
            var spot = SIMD2(anchor.at.x, -anchor.at.y) * ((camera.distance - pose.height) / camera.focal), yaw = anchor.yaw, score: Float = 0
            for round in 0..<3 {
                let turn = lean * simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) * pose.turn, at = lean.act(SIMD3(spot.x, spot.y, pose.height))
                guard let v = PieceView(anchor.shape, Placement(turn: turn, at: at), camera) else { return 0 }
                let points = v.outline
                var spots = points.map { camera.place($0.at, height: $0.height) }, center3 = at
                for step in 0..<3 {
                    let reach: Float = round == 0 && step == 0 ? 6 : 3
                    var a = simd_float3x3(diagonal: SIMD3(0.05, 0.05, 0.5)), b = SIMD3<Float>.zero, sum: Float = 0
                    for (k, p) in points.enumerated() {
                        let s = spots[k], q = camera(s), m = line(near: q + center, p.normal, reach: Int(reach))
                        guard m.clarity > 0 else { continue }
                        let near = m.distance / (reach + 1), w = m.clarity * max(0, 1 - near * near), zoom = camera.focal / (camera.distance - s.z), r = s - center3
                        sum += m.clarity * max(0, 1 - m.distance * m.distance / 4)
                        let j = SIMD3(p.normal.x * zoom, -p.normal.y * zoom, simd_dot(p.normal, SIMD2(-r.y, -r.x) * zoom))
                        a += simd_float3x3(j * j.x, j * j.y, j * j.z) * w
                        b += j * m.distance * w
                    }
                    score = sum / Float(max(1, points.count))
                    let d = a.inverse * b, spin = simd_quatf(angle: d.z, axis: SIMD3(0, 0, 1)), moved = center3 + SIMD3(d.x, d.y, 0)
                    spot += SIMD2(d.x, d.y); yaw += d.z
                    for k in spots.indices { spots[k] = spin.act(spots[k] - center3) + moved }
                    center3 = moved
                }
            }
            return score
        }
    }

    /// Finds the camera for which the most pieces lie flat.
    func tuned(_ anchors: [Anchor]) -> Trial {
        func value(_ t: Trial) -> Float {
            // A few of the pieces lean on others or were taken for something else.
            let s = closeness(anchors, t).sorted(by: >)
            return s.prefix(max(1, s.count * 7 / 10)).reduce(0, +) / Float(max(1, s.count * 7 / 10))
        }
        // The distance first, because it matters most.
        let distances = (-6...12).map { Trial(distance: overhead.distance * (1 + Float($0) / 100), lean: .zero) }, values = distances.map(value)
        let first = values.indices.max { values[$0] < values[$1] }!
        var best = distances[first], top = values[first]
        for k in 0..<5 {
            let size = pow(0.5, Float(k))
            var isBetter = true
            for _ in 0..<8 where isBetter {
                isBetter = false
                var steps: [Trial] = []
                for d in [-1, 1] as [Float] {
                    var t = best; t.lean.x += d * 0.03 * size; steps.append(t)
                    t = best; t.lean.y += d * 0.03 * size; steps.append(t)
                    t = best; t.distance *= 1 + d * 0.015 * size; steps.append(t)
                }
                for t in steps { let v = value(t); if v > top + 1e-4 { top = v; best = t; isBetter = true } }
            }
        }
        return best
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
    /// Common, large and flat parts are the best to measure by.
    private var rulers: [Int] {
        parts.indices.filter { k in
            guard let s = parts[k].shape, let p = s.poses.first else { return false }
            return p.height < 2.5 && p.size.y > 7 && p.size.x > 22 && p.size.x < 52
        }.sorted { parts[$0].quantity > parts[$1].quantity }
    }

    /// Pieces that are surely there, even when the camera is not quite where it was assumed to be.
    private func anchors(in scene: SearchScene, _ light: Plastic.Light, share: Float, most: Int) -> [Anchor] {
        let kept = Colors()
        var found: [(shape: Shape, fit: Fit)] = []
        for k in rulers.prefix(16) {
            let evidence = evidence(parts[k].color, light), shape = parts[k].shape!
            for f in scene.search(shape, evidence: evidence, colors: kept[parts[k].color, { scene.colorMap(evidence) }]) where f.marks.share > share && f.marks.outline > 0.7 && !found.contains(where: { $0.fit.view.overlap(f.view) > 0.2 }) { found.append((shape, f)) }
            if found.count >= most { break }
        }
        return scene.anchors(found)
    }

    /// Finds out how the camera stands above the table. First the studs in the picture give a rough idea, then pieces that lie flat, with all
    /// their edges in view, a precise one. Takes about two seconds, or one if it still stands as it did before, which is `known`.
    /// Nothing when there are no studs to go by.
    public func survey(_ photo: Photo, isFlash: Bool, focal: Float? = nil, known: TableCamera? = nil) -> TableCamera? {
        let light: Plastic.Light = isFlash ? .flash : .room
        if let known {
            let scene = SearchScene(photo, camera: known), found = anchors(in: scene, light, share: 0.65, most: 10)
            if found.count >= 8 {
                let camera = scene.camera(for: scene.tuned(found))
                if abs(camera.distance / known.distance - 1) < 0.03 { return camera }
            }
        }
        guard let rough = Calibration(TableScene(photo), focal: focal ?? TableCamera.focal(width: photo.width, height: photo.height))?.camera else { return nil }
        let scene = SearchScene(photo, camera: rough), found = anchors(in: scene, light, share: 0.5, most: 16)
        return found.count < 4 ? rough : scene.camera(for: scene.tuned(found))
    }
}
