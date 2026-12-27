import CoreGraphics
@testable import ManualKit

/// Draws bricks the way building manuals do, so that recognition can be tested without any artwork.
enum Toy {
    static let paper = RGB(136, 144, 147)
    static let grey = RGB(116, 118, 118), tan = RGB(201, 184, 131), black = RGB(45, 45, 45)

    /// A box of `l` × `w` studs, `plates` high.
    static func box(_ l: Int, _ w: Int, plates: Int, studs: Bool = true) -> PartSolid {
        let cell = PartSolid.Profile.cell, across = Int((Float(l) * View.stud / cell).rounded()), deep = Int((Float(w) * View.stud / cell).rounded()), high = Float(plates) * View.plate
        var body = PartSolid(axis: 2, length: high, profile: .init(width: across, height: deep, cells: [Bool](repeating: true, count: across * deep)))
        if studs { for i in 0..<l { for j in 0..<w { body.studs.append(.init(foot: SIMD3(Float(i) * 8 + 4, Float(j) * 8 + 4, high), axis: 2, sign: 1)) } } }
        body.misfit = 0
        return body
    }

    /// A body standing at a place of the model, in millimetres.
    struct Brick {
        var body: PartSolid, color: RGB, at = SIMD3<Float>(0, 0, 0), isNew = false
        /// Somewhere in the middle of its upper side.
        var middle: SIMD3<Float> { at + SIMD3(body.size.x / 2, body.size.y / 2, body.size.z) }
    }

    struct Picture {
        var bitmap: Bitmap
        var mask: [Bool]
        /// Where the model's origin is.
        var origin: SIMD2<Float>
        let projection: Projection

        /// The pixel that shows a point of the model.
        func pixel(_ p: SIMD3<Float>) -> (x: Int, y: Int) { let q = projection(p) + origin; return (Int(q.x), Int(q.y)) }
    }

    /// `bricks` go from the back to the front; a red outline runs around the new ones as a whole. Everything is drawn at twice the size and then shrunk, which softens
    /// the lines the way they are in print.
    static func draw(_ bricks: [Brick], camera: Camera, margin: Int = 14) -> Picture {
        let projection = Projection(Camera(scale: 2 * camera.scale, mirrored: camera.mirrored))
        let views = bricks.map { PartView($0.body, projection, mirrored: camera.mirrored) }
        let corners = zip(bricks, views).map { projection($0.at) - $1.origin }
        let low = corners.reduce(corners[0]) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }
        let ends = zip(corners, views).map { $0 + SIMD2(Float($1.width), Float($1.height)) }
        let high = ends.reduce(ends[0]) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
        let w = Int(high.x - low.x) / 2 + 2 * margin + 1, h = Int(high.y - low.y) / 2 + 2 * margin + 1
        var large = Bitmap(width: 2 * w, height: 2 * h, fill: paper), covered = [Bool](repeating: false, count: 4 * w * h), top = [Int](repeating: -1, count: 4 * w * h)
        for (k, brick) in bricks.enumerated() {
            // Black plastic has light lines, or none would be seen on it.
            let ink = brick.color.luma < 60 ? RGB(188, 190, 191) : RGB(8, 8, 8)
            let v = views[k], dx = Int((corners[k].x - low.x).rounded()) + 2 * margin, dy = Int((corners[k].y - low.y).rounded()) + 2 * margin
            func kind(_ x: Int, _ y: Int) -> UInt8 { x >= 0 && y >= 0 && x < v.width && y < v.height ? v.kinds[y * v.width + x] : 0 }
            func isNear(_ r: Int, _ x: Int, _ y: Int, _ test: (UInt8) -> Bool) -> Bool {
                for j in -r...r { for i in -r...r where i * i + j * j <= r * r + 1 { if test(kind(x + i, y + j)) { return true } } }
                return false
            }
            func shade(_ f: Float) -> RGB { RGB(UInt8(Float(brick.color.r) * f), UInt8(Float(brick.color.g) * f), UInt8(Float(brick.color.b) * f)) }
            for y in -6..<(v.height + 6) { for x in -6..<(v.width + 6) {
                let here = kind(x, y)
                guard here != 0 else {
                    if isNear(1, x, y, { $0 != 0 }) { large[x + dx, y + dy] = ink; covered[(y + dy) * 2 * w + x + dx] = true; top[(y + dy) * 2 * w + x + dx] = k }
                    continue
                }
                let plastic: RGB = switch here {
                case PartView.Kind.left: shade(0.925)
                case PartView.Kind.right: shade(1.035)
                // Boxes have no slanted sides; these are the cells right on an edge.
                case PartView.Kind.slanted, PartView.Kind.stem: ink
                default: brick.color
                }
                large[x + dx, y + dy] = isNear(1, x, y, { $0 != here }) ? ink : plastic
                covered[(y + dy) * 2 * w + x + dx] = true; top[(y + dy) * 2 * w + x + dx] = k
            } }
        }
        // The outline disappears behind whatever stands in front of a new brick.
        for y in 5..<(2 * h - 5) { for x in 5..<(2 * w - 5) {
            let i = y * 2 * w + x, k = top[i]
            guard k >= 0, bricks[k].isNew, [i - 1, i + 1, i - 2 * w, i + 2 * w].contains(where: { top[$0] < 0 || !bricks[top[$0]].isNew }) else { continue }
            for b in -4...4 { for a in -4...4 where a * a + b * b <= 17 {
                let o = top[i + b * 2 * w + a]
                if o < 0 || (!bricks[o].isNew && o < k) { large[x + a, y + b] = RGB(200, 12, 34) }
            } }
        } }
        let mask = (0..<(w * h)).map { i in let k = 4 * w * (i / w) + 2 * (i % w); return covered[k] || covered[k + 1] || covered[k + 2 * w] || covered[k + 2 * w + 1] }
        return Picture(bitmap: large.resized(width: w, height: h), mask: mask, origin: SIMD2(Float(margin), Float(margin)) - low / 2, projection: Projection(camera))
    }

    /// The part as a parts box shows it.
    static func partPicture(_ body: PartSolid, _ color: RGB) -> PartPicture {
        let p = draw([Brick(body: body, color: color)], camera: Camera(scale: Recognizer.pictureResolution, mirrored: false), margin: 4)
        return PartPicture(bitmap: p.bitmap, mask: p.mask, bounds: PixelRect(x: 0, y: 0, width: p.bitmap.width, height: p.bitmap.height), background: paper)
    }

    static func drawing(_ picture: Picture, step: Int, order: Int, part: Int = 99) -> Drawing {
        Drawing(page: step, step: step, rect: CGRect(x: 0, y: 0, width: picture.bitmap.width, height: picture.bitmap.height), bitmap: picture.bitmap, background: paper,
                pointsPerPixel: CGSize(width: 1, height: 1), order: order, isCallout: false, part: part)
    }
}
