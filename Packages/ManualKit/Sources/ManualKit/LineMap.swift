import Foundation
import simd

/// The printed lines of a drawing, as points between the pixels with the direction the line runs in.
struct LineMap: Sendable {
    struct Point: Sendable {
        var at: SIMD2<Float>
        /// Unit vector along the line.
        var along: SIMD2<Float>
        /// Belongs to a red outline or a green arrow, which are printed over the model.
        var isOverlay: Bool
    }

    let width: Int, height: Int
    let points: [Point]
    /// Number of the point in every pixel, or -1.
    let number: [Int32]

    /// Dark lines on light plastic and light lines on dark plastic: wherever the brightness has a crease that is at least `crease` sharp.
    init(_ bitmap: Bitmap, overlay: [Bool], crease: Float = 7) {
        let w = bitmap.width, h = bitmap.height
        width = w; height = h
        var number = [Int32](repeating: -1, count: w * h), points: [Point] = []
        guard w > 6, h > 6 else { self.number = number; self.points = points; return }
        // Softened with the weights 1 4 6 4 1 both ways, which joins the two sides of a line.
        var soft = [Float](repeating: 0, count: w * h), rows = soft
        bitmap.pixels.withUnsafeBufferPointer { p in rows.withUnsafeMutableBufferPointer { r in soft.withUnsafeMutableBufferPointer { s in
            for y in 0..<h {
                var line = [Float](repeating: 0, count: w + 4)
                for x in 0..<w { let c = p[y * w + x]; line[x + 2] = Float(c.r) * 0.25 + Float(c.g) * 0.6 + Float(c.b) * 0.15 }
                line[0] = line[2]; line[1] = line[2]; line[w + 2] = line[w + 1]; line[w + 3] = line[w + 1]
                for x in 0..<w { r[y * w + x] = (line[x] + line[x + 4] + 4 * (line[x + 1] + line[x + 3]) + 6 * line[x + 2]) / 16 }
            }
            for y in 0..<h {
                let a = max(0, y - 2) * w, b = max(0, y - 1) * w, c = y * w, d = min(h - 1, y + 1) * w, e = min(h - 1, y + 2) * w
                for x in 0..<w { s[c + x] = (r[a + x] + r[e + x] + 4 * (r[b + x] + r[d + x]) + 6 * r[c + x]) / 16 }
            }
        } } }
        points.reserveCapacity(w * h / 12)
        soft.withUnsafeBufferPointer { s in number.withUnsafeMutableBufferPointer { number in
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let i = y * w + x, m = s[i]
                let xx = s[i - 1] + s[i + 1] - 2 * m, yy = s[i - w] + s[i + w] - 2 * m
                // Most pixels are flat.
                // Corners see less of a thin line than sides do; without the factor slanted lines would seem up to two degrees flatter than they are.
                let xy = (s[i - w - 1] + s[i + w + 1] - s[i - w + 1] - s[i + w - 1]) * (1.16 / 4)
                guard abs(xx) + abs(yy) + abs(xy) > crease * 0.7 else { continue }
                let mean = (xx + yy) / 2, half = (xx - yy) / 2, root = (half * half + xy * xy).squareRoot()
                let bend = mean >= 0 ? mean + root : mean - root
                guard abs(bend) > crease else { continue }
                // The direction in which it bends most, across the line.
                var across = abs(half + (mean >= 0 ? root : -root)) > abs(xy) ? SIMD2(half + (mean >= 0 ? root : -root), xy) : SIMD2(xy, -half + (mean >= 0 ? root : -root))
                let size = simd_length(across)
                guard size > 1e-6 else { continue }
                across /= size
                let slope = SIMD2(s[i + 1] - s[i - 1], s[i + w] - s[i - w]) / 2, t = -simd_dot(slope, across) / bend, shift = across * t
                guard abs(shift.x) <= 0.6, abs(shift.y) <= 0.6 else { continue }
                number[i] = Int32(points.count)
                points.append(Point(at: SIMD2(Float(x) + 0.5, Float(y) + 0.5) + shift, along: SIMD2(-across.y, across.x), isOverlay: overlay[i]))
            } }
        } }
        self.number = number
        self.points = points
    }

    /// The closest point of a line that runs along `direction` past `p`, looked for within `reach` pixels: how far it is to the side, positive
    /// to the left of the direction.
    @inline(__always)
    func offset(from p: SIMD2<Float>, along direction: SIMD2<Float>, reach: Float, turn: Float = 0.9) -> Float? {
        let left = SIMD2(-direction.y, direction.x), r = Int(reach.rounded(.up)), cx = Int(p.x), cy = Int(p.y)
        guard cx + r >= 0, cy + r >= 0, cx - r < width, cy - r < height else { return nil }
        var best: Float?
        for y in max(0, cy - r)...min(height - 1, cy + r) { for x in max(0, cx - r)...min(width - 1, cx + r) {
            let k = number[y * width + x]
            guard k >= 0 else { continue }
            let q = points[Int(k)], d = q.at - p, side = simd_dot(d, left)
            guard abs(simd_dot(d, direction)) <= 1.1, abs(side) <= reach, abs(simd_dot(q.along, direction)) > turn else { continue }
            if abs(side) < abs(best ?? .infinity) { best = side }
        } }
        return best
    }
}

/// How a drawing shows the model: the usual viewing angle, and in most large drawings the slight perspective of a camera about a metre away.
struct DrawingCamera: Sendable {
    /// Page directions of the world's axes where the camera points at, in pixels per millimetre.
    let axes: simd_float3x2
    /// Points from the model to the viewer.
    let toViewer: SIMD3<Float>
    /// Where the camera points at, in pixels.
    var center: SIMD2<Float>
    /// 1 / distance of the camera in millimetres; 0 without perspective.
    var nearness: Float
    /// Share of the lines that run along one of the axes as they should.
    var agreement: Float = 0

    /// Page directions of the model's axes in building drawings, at the size of the parts boxes: these are drawn from a little lower down.
    static let drawn: (a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>) = (SIMD2(2.1575, -0.8680), SIMD2(1.5025, 1.2300), SIMD2(0, -2.300))

    /// The camera of a building drawing.
    init(drawing mirrored: Bool, center: SIMD2<Float>, nearness: Float = 0) {
        func turned(_ v: SIMD2<Float>) -> SIMD2<Float> { (mirrored ? SIMD2(v.x, -v.y) : v) * View.drawingScale }
        let p = Projection(turned(Self.drawn.a), turned(Self.drawn.b) * (mirrored ? 1 : -1), Self.drawn.c * View.drawingScale, up: SIMD3(0, 0, 1))
        axes = simd_float3x2(p.axes.0, p.axes.1, p.axes.2)
        toViewer = p.toViewer
        self.center = center
        self.nearness = nearness
    }

    init(_ camera: Camera, center: SIMD2<Float>, nearness: Float = 0) {
        let p = Projection(camera)
        axes = simd_float3x2(p.axes.0, p.axes.1, p.axes.2)
        toViewer = p.toViewer
        self.center = center
        self.nearness = nearness
    }

    /// Where a point shows up that lies `u` millimetres from something that is drawn at `q` and `zoom` times as large as usual.
    @inline(__always)
    func place(_ u: SIMD3<Float>, from q: SIMD2<Float>, zoom: Float) -> SIMD2<Float> {
        let p = axes * u * zoom
        return nearness == 0 ? q + p : center + ((q - center) + p) / (1 - zoom * nearness * simd_dot(toViewer, u))
    }

    /// Page direction of a line at `q` that runs along `v` in the world.
    @inline(__always)
    func direction(_ v: SIMD3<Float>, at q: SIMD2<Float>) -> SIMD2<Float> { axes * v + (q - center) * (nearness * simd_dot(toViewer, v)) }

    /// Works out the perspective from how the lines of a drawing fan out.
    init(drawing mirrored: Bool, lines: LineMap) {
        let middle = SIMD2(Float(lines.width), Float(lines.height)) / 2
        let flat = DrawingCamera(drawing: mirrored, center: middle)
        let use = lines.points.indices.filter { !lines.points[$0].isOverlay }
        // Every so many points, so that large drawings do not take longer than small ones.
        let some = stride(from: 0, to: use.count, by: max(1, use.count / 6000)).map { lines.points[use[$0]] }
        func share(_ c: DrawingCamera) -> Float {
            let fitting: Int = some.count { (p: LineMap.Point) -> Bool in c.error(of: p, within: 0.02) != nil }
            return Float(fitting) / Float(max(1, some.count))
        }
        var best = flat
        best.agreement = share(flat)
        for start: Float in [0, 1 / 1100] {
            var c = flat
            c.nearness = start
            for round in 0..<8 {
                guard let next = c.refined(some, within: round < 2 ? 0.07 : round < 5 ? 0.04 : 0.02, middle: middle) else { break }
                c = next
            }
            c.agreement = share(c)
            // Without perspective unless there is a good reason.
            if c.agreement > best.agreement + 0.02 { best = c }
        }
        self = best
    }

    /// Sine of the angle between a line and the closest axis, and which axis that is; nothing if it is none of them.
    private func error(of p: LineMap.Point, within limit: Float) -> (axis: Int, sine: Float)? {
        var out: (Int, Float)?
        for v in 0..<3 {
            let d = direction(SIMD3(v == 0 ? 1 : 0, v == 1 ? 1 : 0, v == 2 ? 1 : 0), at: p.at), sine = (d.x * p.along.y - d.y * p.along.x) / simd_length(d)
            if abs(sine) < limit, abs(sine) < abs(out?.1 ?? .infinity) { out = (v, sine) }
        }
        return out
    }

    /// One step of a least-squares fit to the lines that run along an axis already, more or less.
    private func refined(_ points: [LineMap.Point], within limit: Float, middle: SIMD2<Float>) -> DrawingCamera? {
        // Unknown are the nearness n in units of 1/1000, and n times the centre, counted from the middle in units of 1000 pixels.
        var m = simd_float3x3(diagonal: SIMD3(repeating: 0)), r = SIMD3<Float>.zero, count: Float = 0
        for p in points {
            guard let (v, _) = error(of: p, within: limit) else { continue }
            let a = axes[v], n = simd_length(a), dv = toViewer[v], q = (p.at - middle) / 1000
            // cross(a, m) + dv (n cross(q, m) - cross(n c, m)) = 0
            let row = SIMD3(dv * (q.x * p.along.y - q.y * p.along.x), -dv * p.along.y, dv * p.along.x) / n, value = -(a.x * p.along.y - a.y * p.along.x) / n
            m += simd_float3x3(columns: (row * row.x, row * row.y, row * row.z))
            r += row * value
            count += 1
        }
        guard count > 60 else { return nil }
        // The camera points somewhere near the middle, which is all that is known about small drawings.
        m[1][1] += count * 0.002; m[2][2] += count * 0.002
        m[0][0] += count * 1e-6
        let s = m.inverse * r
        guard s.x.isFinite, abs(s.x) < 3 else { return nil }
        var c = self
        c.nearness = max(0, s.x) / 1000
        c.center = s.x > 0.2 ? middle + SIMD2(s.y, s.z) / s.x * 1000 : middle
        return c
    }
}

extension DrawingCamera {
    /// How much larger than usual a drawing is, going by the distance between neighbouring studs, which is 8 mm on all of LEGO. Nothing if there are too few.
    func zoom(studs: [SIMD2<Float>]) -> Float? {
        var found: [Float] = []
        for p in studs {
            // From one stud to the next along either side.
            for v in [SIMD3<Float>(8, 0, 0), SIMD3(0, 8, 0)] {
                let d = direction(v, at: p), length = simd_length(d), unit = d / length
                var best: (off: Float, zoom: Float)?
                for q in studs {
                    let e = q - p, along = simd_dot(e, unit), aside = abs(unit.x * e.y - unit.y * e.x)
                    guard along > 0.74 * length, along < 1.26 * length, aside < 1.6 else { continue }
                    if aside < best?.off ?? .infinity { best = (aside, along / length) }
                }
                if let best { found.append(best.zoom) }
            }
        }
        guard found.count >= 4 else { return nil }
        found.sort()
        // The middle of the densest part: stray pairs lie anywhere.
        var most = 0, zoom: Float = 1
        for (i, z) in found.enumerated() {
            var j = i
            while j < found.count, found[j] < z * 1.05 { j += 1 }
            if j - i > most { most = j - i; zoom = found[(i + j - 1) / 2] }
        }
        return most >= 4 && most * 2 >= found.count ? zoom : nil
    }
}
