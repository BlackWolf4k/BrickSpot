import BrickParts
import CoreGraphics
import Foundation
import simd
import Testing
@testable import ManualKit

/// Exact shapes and how they are laid over drawings.
@Suite struct ShapeTests {
    /// A plain box standing in the model, in millimetres.
    struct Block {
        var size: SIMD3<Float>, at: SIMD3<Float>, color: RGB

        var mesh: Mesh {
            var m = Mesh()
            func corner(_ i: Int) -> SIMD3<Float> { SIMD3(i & 1 == 0 ? 0 : size.x, i & 2 == 0 ? 0 : size.y, i & 4 == 0 ? 0 : size.z) }
            for q in [[0, 1, 3, 2], [4, 5, 7, 6], [0, 1, 5, 4], [2, 3, 7, 6], [0, 2, 6, 4], [1, 3, 7, 5]] {
                for k in [0, 1, 2, 0, 2, 3] { m.corners.append(corner(q[k])) }
                m.colors += [16, 16]; m.roles += [.body, .body]
            }
            for (a, b) in [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)] { m.edges += [corner(a), corner(b)] }
            return m
        }
        var middle: SIMD3<Float> { at + size / 2 }
    }

    /// Prints blocks from the back to the front, the way a manual does.
    static func printed(_ blocks: [Block], _ camera: DrawingCamera, origin: SIMD2<Float>, size: (Int, Int)) throws -> (bitmap: Bitmap, outlines: [CGPath]) {
        let k: CGFloat = 1, context = try #require(CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: size.0 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func color(_ c: RGB, _ f: Float = 1) -> CGColor { CGColor(srgbRed: CGFloat(Float(c.r) * f) / 255, green: CGFloat(Float(c.g) * f) / 255, blue: CGFloat(Float(c.b) * f) / 255, alpha: 1) }
        context.translateBy(x: 0, y: CGFloat(size.1)); context.scaleBy(x: k, y: -k)
        context.setFillColor(color(Toy.paper)); context.fill(CGRect(x: 0, y: 0, width: size.0, height: size.1))
        context.setLineWidth(1.8); context.setLineJoin(.round); context.setStrokeColor(color(RGB(8, 8, 8)))
        var outlines: [CGPath] = []
        for b in blocks {
            func page(_ p: SIMD3<Float>) -> CGPoint { let q = camera.place(b.at + p, from: origin, zoom: 1); return CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)) }
            let s = b.size, d = camera.toViewer
            // The three sides that face the camera.
            let x = d.x > 0 ? s.x : 0, y = d.y > 0 ? s.y : 0
            let sides: [([SIMD3<Float>], Float)] = [
                ([SIMD3(0, 0, s.z), SIMD3(s.x, 0, s.z), SIMD3(s.x, s.y, s.z), SIMD3(0, s.y, s.z)], 1),
                ([SIMD3(x, 0, 0), SIMD3(x, s.y, 0), SIMD3(x, s.y, s.z), SIMD3(x, 0, s.z)], camera.axes[1].x * d.y < 0 ? 0.925 : 1.035),
                ([SIMD3(0, y, 0), SIMD3(s.x, y, 0), SIMD3(s.x, y, s.z), SIMD3(0, y, s.z)], camera.axes[0].x * d.x < 0 ? 0.925 : 1.035)]
            let all = CGMutablePath()
            for (corners, shade) in sides {
                let path = CGMutablePath()
                path.addLines(between: corners.map(page)); path.closeSubpath()
                context.addPath(path); context.setFillColor(color(b.color, shade)); context.drawPath(using: .fillStroke)
                all.addPath(path)
            }
            outlines.append(all)
        }
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var out = Bitmap(width: size.0, height: size.1, fill: Toy.paper)
        for y in 0..<size.1 { for x in 0..<size.0 { let i = y * context.bytesPerRow + 4 * x; out[x, y] = RGB(data[i], data[i + 1], data[i + 2]) } }
        return (out, outlines)
    }

    static func analysis(_ bitmap: Bitmap) -> DrawingAnalysis {
        DrawingAnalysis(Drawing(page: 1, step: 1, rect: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height), bitmap: bitmap, background: Toy.paper, pointsPerPixel: CGSize(width: 1, height: 1), order: 0, isCallout: false, part: 99), scale: View.drawingScale)
    }

    /// Share of the pixels in either area that lie in both.
    static func agreement(_ a: (Int, Int) -> Bool, _ b: (Int, Int) -> Bool, _ size: (Int, Int)) -> Float {
        var both = 0, any = 0
        for y in 0..<size.1 { for x in 0..<size.0 { let p = a(x, y), q = b(x, y); if p && q { both += 1 }; if p || q { any += 1 } } }
        return Float(both) / Float(max(1, any))
    }

    static func path(_ lines: [[SIMD2<Float>]]) -> CGPath {
        let path = CGMutablePath()
        for l in lines { path.addLines(between: l.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }); path.closeSubpath() }
        return path
    }

    @Test(arguments: [false, true]) func shapesHideWhatIsBehindThem(mirrored: Bool) throws {
        let size = (300, 260), camera = DrawingCamera(drawing: mirrored, center: SIMD2(150, 130))
        let far = Block(size: SIMD3(32, 16, 9.6), at: SIMD3(0, 0, 0), color: Toy.tan)
        // One stud closer to the viewer along both axes, and standing on something higher.
        let d = camera.toViewer
        let near = Block(size: SIMD3(16, 16, 9.6), at: SIMD3(d.x > 0 ? 24 : -8, d.y > 0 ? 16 : -16, 3.2), color: Toy.grey)
        let (bitmap, whole) = try Self.printed([far, near], camera, origin: SIMD2(110, 130), size: size)
        let a = Self.analysis(bitmap), store = SightStore([far.mesh, near.mesh])
        #expect(a.groups.camera.mirrored == mirrored)
        let owner = a.faces.faces.map { f -> Int in f.color.luma < InkMap.inkLuma ? -1 : f.color.distance(to: Toy.tan) < f.color.distance(to: Toy.grey) ? 0 : 1 }
        let fitter = LateFitter(analysis: a, sights: store, owner: owner, zoom: 1), poses = [fitter.pose(of: 0, entry: 0), fitter.pose(of: 1, entry: 1)]
        for (p, b) in [far, near].enumerated() {
            let pose = try #require(poses[p]), expected = camera.place(b.middle, from: SIMD2(110, 130), zoom: 1)
            #expect(simd_distance(pose.fit.at, expected) < 1.5, "\(pose.fit.at) instead of \(expected)")
            #expect(abs(pose.fit.zoom - 1) < 0.02)
        }
        var painter = PiecePainter(analysis: a, sights: store, owner: owner, poses: poses, fits: { f, p in owner[f] == p }, isYoung: { _, _ in true })
        let out = painter.run(), shown = out.outlines.map(Self.path)
        #expect(out.isExact == [true, true])
        func inside(_ p: CGPath, _ x: Int, _ y: Int) -> Bool { p.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), using: .winding) }
        #expect(Self.agreement({ inside(shown[1], $0, $1) }, { inside(whole[1], $0, $1) }, size) > 0.95)
        #expect(Self.agreement({ inside(shown[0], $0, $1) }, { inside(whole[0], $0, $1) && !inside(whole[1], $0, $1) }, size) > 0.95)
    }

    @Test(arguments: [Float(0.9), 1, 1.07]) func studsTellTheSize(zoom: Float) throws {
        let camera = DrawingCamera(drawing: false, center: SIMD2(200, 200))
        func grid(_ l: Int, _ w: Int) -> [SIMD2<Float>] { (0..<l).flatMap { i in (0..<w).map { camera.place(SIMD3(Float(i) * 8, Float($0) * 8, 0), from: SIMD2(150, 200), zoom: zoom) } } }
        #expect(abs(try #require(camera.zoom(studs: grid(6, 2))) - zoom) < 0.01)
        #expect(camera.zoom(studs: grid(2, 1)) == nil)
    }

    @Test func outlinesAreSharperThanPixels() throws {
        // A disc whose border runs through the pixels.
        let r: Float = 20.3, middle = SIMD2<Float>(30.4, 29.8)
        let lines = Contour.trace(width: 60, height: 60, tolerance: 0.1) { min(1, max(0, r - simd_distance(SIMD2(Float($0) + 0.5, Float($1) + 0.5), middle) + 0.5)) }
        #expect(lines.count == 1)
        for p in try #require(lines.first) { #expect(abs(simd_distance(p, middle) - r) < 0.15) }
        let again = Contour.unpacked(Contour.packed(lines))
        #expect(again.map(\.count) == lines.map(\.count))
        for (p, q) in zip(again.joined(), lines.joined()) { #expect(simd_distance(p, q) < 0.1) }
    }
}
