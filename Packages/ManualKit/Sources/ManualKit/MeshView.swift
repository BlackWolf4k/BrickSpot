import BrickParts
import CoreGraphics
import Foundation
import simd

extension PartView {
    /// The exact part, drawn from its library shape.
    init(_ mesh: Mesh, _ projection: Projection, mirrored: Bool) {
        let d = projection.toViewer
        let points = mesh.corners.map { p -> SIMD3<Float> in let q = projection(p); return SIMD3(q.x, q.y, simd_dot(p, d)) }
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for q in points { low = simd_min(low, SIMD2(q.x, q.y)); high = simd_max(high, SIMD2(q.x, q.y)) }
        low -= 3; high += 3
        self.init(width: Int(high.x - low.x) + 1, height: Int(high.y - low.y) + 1, kinds: [])
        origin = -low
        var raster = Raster(width: width, height: height)
        raster.draw(points.map { SIMD3($0.x - low.x, $0.y - low.y, $0.z) })
        // What each triangle shows.
        let kindOf = (0..<mesh.triangleCount).map { t -> UInt8 in
            let a = mesh.corners[3 * t], n = simd_cross(mesh.corners[3 * t + 1] - a, mesh.corners[3 * t + 2] - a), size = simd_length(n)
            guard size > 0 else { return Kind.slanted }
            var unit = n / size
            if simd_dot(unit, d) < 0 { unit = -unit }
            let isStraight = simd_reduce_max(simd_abs(unit)) > 0.9995
            if mesh.roles[t] == .stud { return isStraight ? Kind.cap : Kind.stem }
            return isStraight ? Self.kind(facing: unit.rounded(.toNearestOrAwayFromZero), projection, mirrored: mirrored) : Kind.slanted
        }
        kinds = raster.triangle.map { $0 < 0 ? Kind.nothing : kindOf[Int($0)] }
        triangles = raster.triangle
        lines = Self.lines(mesh, raster, width, height) { p in let q = projection(p); return SIMD3(q.x - low.x, q.y - low.y, simd_dot(p, d)) }
    }

    /// The exact part where it lies in a drawing, pixel for pixel; `corner` is the pixel of the drawing at the picture's top left.
    static func laid(_ mesh: Mesh, _ sight: PartSight, _ f: FitPlate.Fit, camera: DrawingCamera) -> (view: PartView, corner: SIMD2<Int>) {
        let m = sight.turn.matrix, d = camera.toViewer
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        var points = mesh.corners.map { p -> SIMD3<Float> in
            let u = m * (p - sight.middle), q = camera.place(u, from: f.at, zoom: f.zoom)
            low = simd_min(low, q); high = simd_max(high, q)
            return SIMD3(q.x, q.y, simd_dot(u, d))
        }
        let corner = SIMD2(Int(low.x.rounded(.down)) - 1, Int(low.y.rounded(.down)) - 1), shift = SIMD3(Float(corner.x), Float(corner.y), 0)
        var view = PartView(width: Int(high.x.rounded(.up)) - corner.x + 2, height: Int(high.y.rounded(.up)) - corner.y + 2, kinds: [])
        for i in points.indices { points[i] -= shift }
        var raster = Raster(width: view.width, height: view.height)
        raster.draw(points)
        view.kinds = raster.triangle.map { $0 < 0 ? Kind.nothing : sight.kinds[Int($0)] }
        return (view, corner)
    }

    /// The part's sharp edges as far as they can be seen, and the outlines of whatever stands in front of something else.
    private static func lines(_ mesh: Mesh, _ raster: Raster, _ w: Int, _ h: Int, place: (SIMD3<Float>) -> SIMD3<Float>) -> [Bool] {
        var out = [Bool](repeating: false, count: w * h)
        let near = raster.nearness
        for k in 0..<(mesh.edges.count / 2) {
            let a = place(mesh.edges[2 * k]), b = place(mesh.edges[2 * k + 1]), n = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y)) * 1.5))
            for i in 0...n {
                let p = a + (b - a) * (Float(i) / Float(n)), x = Int(p.x), y = Int(p.y)
                guard x > 0, y > 0, x < w - 1, y < h - 1 else { continue }
                var farthest = Float.infinity
                for yy in y - 1...y + 1 { for xx in x - 1...x + 1 { farthest = min(farthest, near[yy * w + xx]) } }
                if p.z > farthest - 0.25 { out[y * w + x] = true }
            }
        }
        for y in 0..<(h - 1) { for x in 0..<(w - 1) {
            let i = y * w + x
            for j in [i + 1, i + w] where raster.triangle[i] >= 0 || raster.triangle[j] >= 0 {
                if raster.triangle[i] < 0 || raster.triangle[j] < 0 || abs(near[i] - near[j]) > 1.5 { out[near[i] > near[j] ? i : j] = true }
            }
        } }
        return out
    }
}

#if os(macOS) && !RELEASE
extension Diagnostics {
    /// Draws every part from its library shape the way the parts box shows it, and compares the two.
    public static func shapes(_ source: ManualSource, library folder: URL, to out: URL) {
        guard let library = PartLibrary(folder: folder) else { return print("no library in \(folder.path)") }
        let s = structure(source), recognizer = Recognizer(s), pictures = recognizer.pictures, start = Date()
        let camera = Camera(scale: Recognizer.pictureResolution, mirrored: false), turns = Rotation.all.map { ($0, Projection(camera, rotation: $0)) }
        struct Match: Sendable { var overlap: Float = 0, view: PartView?, turn = 0, offset = SIMD2(0, 0), rows: [String] = [], upright: Float = 0 }
        let found: [Match?] = Parallel.map(pictures.count) { i in
            guard let e = library.element(s.inventory[i].elementID ?? ""), let mesh = library.mesh(e.file) else { return nil }
            let p = pictures[i]
            var best = Match()
            for (k, (r, projection)) in turns.enumerated() where projection.toViewer.z > 0 {
                let v = PartView(mesh, projection, mirrored: false)
                let (o, at) = Self.overlap(v, p)
                if r.isUpright { best.upright = max(best.upright, o) }
                if o > best.overlap { best.overlap = o; best.view = v; best.turn = k; best.offset = at }
            }
            if let v = best.view, best.overlap > 0.93 { best.rows = Self.shades(v, mesh, turns[best.turn].0, p, best.offset).map { "\(i) " + $0 } }
            return best
        }
        print("drawn in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        let good = found.compactMap { $0?.overlap }.sorted()
        print("shapes for \(good.count) of \(pictures.count); overlap median \(good[good.count / 2]), above 0.95: \(good.filter { $0 > 0.95 }.count), above 0.9: \(good.filter { $0 > 0.9 }.count); standing upright \(found.filter { ($0?.upright ?? 0) > ($0?.overlap ?? 1) - 0.01 }.count)")
        let colors = [RGB(136, 144, 147), RGB(250, 220, 90), RGB(90, 150, 250), RGB(80, 200, 110), RGB(200, 90, 220), RGB(255, 255, 255), RGB(20, 20, 20)]
        let sheet = DebugSheet(cell: CGSize(width: 118, height: 84))
        for i in pictures.indices.sorted(by: { (found[$0]?.overlap ?? 0, $0) < (found[$1]?.overlap ?? 0, $1) }).prefix(84) {
            var image: CGImage?
            if let v = found[i]?.view { var b = Bitmap(width: v.width, height: v.height, fill: colors[0]); for k in v.kinds.indices { b.pixels[k] = colors[Int(v.kinds[k])] }; image = b.cgImage() }
            let e = library.element(s.inventory[i].elementID ?? "")
            sheet.add([.init(image: pictures[i].bitmap.cgImage(), caption: "\(i) \(e?.file ?? "–") \(String(format: "%.3f", found[i]?.overlap ?? 0))"), .init(image: image, caption: e.map { String(library.title(of: $0.file).prefix(22)) } ?? "")])
        }
        sheet.write(to: out.appendingPathComponent("shapes.png"), columnsOfRows: 7)
        try? found.compactMap { $0?.rows }.joined().joined(separator: "\n").write(to: out.appendingPathComponent("shades.txt"), atomically: true, encoding: .utf8)
    }

    /// Best agreement of the outlines, and where the picture's corner lies in the view.
    static func overlap(_ v: PartView, _ p: PartPicture) -> (Float, SIMD2<Int>) {
        let w = p.bitmap.width, h = p.bitmap.height
        // Both fit tightly around the part; the picture has a line around it.
        let vx = v.width - 6, vy = v.height - 6
        guard abs(vx - w) < 12 + w / 12, abs(vy - h) < 12 + h / 12 else { return (0, SIMD2(0, 0)) }
        var best: (Float, SIMD2<Int>) = (0, SIMD2(0, 0))
        let drawn = Distance.grown(v.kinds.map { $0 != 0 }, v.width, v.height, by: 1)
        func score(_ dx: Int, _ dy: Int, _ step: Int) -> Float {
            var both = 0, any = 0
            for y in stride(from: min(0, -dy), to: max(h, v.height - dy), by: step) { for x in stride(from: min(0, -dx), to: max(w, v.width - dx), by: step) {
                let a = x >= 0 && y >= 0 && x < w && y < h && p.mask[y * w + x], i = x + dx, j = y + dy, b = i >= 0 && j >= 0 && i < v.width && j < v.height && drawn[j * v.width + i]
                if a || b { any += 1; if a && b { both += 1 } }
            } }
            return Float(both) / Float(max(1, any))
        }
        let cx = (v.width - w) / 2, cy = (v.height - h) / 2
        for dy in stride(from: cy - 6, through: cy + 6, by: 2) { for dx in stride(from: cx - 6, through: cx + 6, by: 2) { let o = score(dx, dy, 3); if o > best.0 { best = (o, SIMD2(dx, dy)) } } }
        guard best.0 > 0.8 else { return best }
        let c = best.1; best.0 = 0
        for dy in (c.y - 1)...(c.y + 1) { for dx in (c.x - 1)...(c.x + 1) { let o = score(dx, dy, 1); if o > best.0 { best = (o, SIMD2(dx, dy)) } } }
        return best
    }

    /// Average brightness of every flat side of a part's picture, with the direction it looks in.
    private static func shades(_ v: PartView, _ mesh: Mesh, _ turn: Rotation, _ p: PartPicture, _ at: SIMD2<Int>) -> [String] {
        var sums: [SIMD3<Int32>: (Int, Int, Int)] = [:]
        let w = p.bitmap.width, h = p.bitmap.height, viewer = Projection(Camera(scale: 1, mirrored: false)).toViewer
        for y in 4..<max(5, h - 4) { for x in 4..<max(5, w - 4) {
            let i = x + at.x, j = y + at.y
            guard i > 2, j > 2, i < v.width - 2, j < v.height - 2, p.mask[y * w + x] else { continue }
            let t = v.triangles[j * v.width + i]
            guard t >= 0, mesh.roles[Int(t)] == .body, mesh.colors[Int(t)] == 16 else { continue }
            func normal(_ t: Int32) -> SIMD3<Float> {
                let a = mesh.corners[3 * Int(t)], n = simd_normalize(simd_cross(mesh.corners[3 * Int(t) + 1] - a, mesh.corners[3 * Int(t) + 2] - a))
                var out = SIMD3<Float>.zero
                for k in 0..<3 { out[turn.target[k]] = n[k] * turn.sign[k] }
                return simd_dot(out, viewer) < 0 ? -out : out
            }
            let n = normal(t)
            // Only well inside a side.
            var isInside = true
            for (dx, dy) in [(-3, 0), (3, 0), (0, -3), (0, 3), (2, 2), (-2, 2), (2, -2), (-2, -2)] {
                let q = v.triangles[(j + dy) * v.width + i + dx]
                if q < 0 || abs(simd_dot(normal(q), n)) < 0.999 || mesh.roles[Int(q)] != .body { isInside = false; break }
            }
            guard isInside else { continue }
            let key = SIMD3<Int32>(n * 1000, rounding: .toNearestOrAwayFromZero), o = sums[key] ?? (0, 0, 0)
            sums[key] = (o.0 + 1, o.1 + p.bitmap[x, y].luma, 0)
        } }
        return sums.filter { $0.value.0 >= 12 }.map { "\($0.key.x) \($0.key.y) \($0.key.z) \(Float($0.value.1) / Float($0.value.0)) \($0.value.0)" }
    }
}
#endif
