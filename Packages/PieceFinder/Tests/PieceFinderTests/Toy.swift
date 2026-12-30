import BrickParts
import CoreVideo
import Foundation
import simd
@testable import PieceFinder

/// Simple parts made up for the tests, and photos of them on a white table.
enum Toy {
    /// A solid plate, brick or tile that covers `x` by `y` studs; `height` in millimetres. There may be another stud in the middle of the side at
    /// the end of the first axis.
    static func mesh(_ x: Int, _ y: Int, height: Float = 3.2, hasStuds: Bool, hasSideStud: Bool = false) -> Mesh {
        var m = Mesh()
        func add(_ p: [SIMD3<Float>], _ role: Mesh.Role) {
            for k in 1..<(p.count - 1) { m.corners += [p[0], p[k], p[k + 1]]; m.colors.append(16); m.roles.append(role) }
        }
        /// An upright prism over a ring of points that runs counterclockwise, laid down if `isLying` so that it points along the first axis.
        func prism(_ ring: [SIMD2<Float>], _ low: Float, _ high: Float, _ role: Mesh.Role, hasUprights: Bool, isLying: Bool = false) {
            func point(_ q: SIMD2<Float>, _ z: Float) -> SIMD3<Float> { isLying ? SIMD3(z, q.x, q.y) : SIMD3(q, z) }
            add(ring.map { point($0, high) }, role)
            add(ring.reversed().map { point($0, low) }, role)
            for (k, a) in ring.enumerated() {
                let b = ring[(k + 1) % ring.count]
                add([point(a, low), point(b, low), point(b, high), point(a, high)], role)
                m.edges += [point(a, low), point(b, low), point(a, high), point(b, high)]
                if hasUprights { m.edges += [point(a, low), point(a, high)] }
            }
        }
        let half = SIMD2(Float(x), Float(y)) * 4
        prism([SIMD2(-half.x, -half.y), SIMD2(half.x, -half.y), half, SIMD2(-half.x, half.y)], 0, height, .body, hasUprights: true)
        if hasStuds {
            for i in 0..<x { for j in 0..<y {
                let c = SIMD2(Float(i) * 8 + 4, Float(j) * 8 + 4) - half
                prism((0..<16).map { c + 2.4 * SIMD2(cos(Float($0) * .pi / 8), sin(Float($0) * .pi / 8)) }, height, height + 1.7, .stud, hasUprights: false)
                m.studs.append((SIMD3(c, height), SIMD3(0, 0, 1)))
            } }
        }
        if hasSideStud {
            prism((0..<16).map { SIMD2(0, height / 2) + 2.4 * SIMD2(cos(Float($0) * .pi / 8), sin(Float($0) * .pi / 8)) }, half.x, half.x + 1.7, .stud, hasUprights: false, isLying: true)
            m.studs.append((SIMD3(half.x, 0, height / 2), SIMD3(1, 0, 0)))
        }
        return m
    }

    /// A smooth round rod, in millimetres. Only its ends have edges.
    static func rod(radius: Float, length: Float) -> Mesh {
        var m = Mesh()
        let ring = (0..<16).map { radius * SIMD2(cos(Float($0) * .pi / 8), sin(Float($0) * .pi / 8)) }
        func add(_ corners: [SIMD3<Float>]) { m.corners += corners; m.colors.append(16); m.roles.append(.body) }
        for (k, a) in ring.enumerated() {
            let b = ring[(k + 1) % ring.count], low = [SIMD3(0, a.x, a.y), SIMD3(0, b.x, b.y)], high = low.map { $0 + SIMD3(length, 0, 0) }
            add([low[0], low[1], high[1]]); add([low[0], high[1], high[0]])
            add([.zero, low[1], low[0]]); add([SIMD3(length, 0, 0), high[0], high[1]])
            m.edges += low + high
        }
        return m
    }

    /// Colours as in the real set: LDraw's number, and what the camera makes of it in the light of the flash.
    enum Color: Int { case darkGrey = 72, tan = 19, darkTan = 28, black = 0, clearOrange = 182
        var look: SIMD3<Float> {
            switch self {
            case .darkGrey: SIMD3(0.28, 0.30, 0.31)
            case .tan: SIMD3(1.01, 0.90, 0.65)
            case .darkTan: SIMD3(0.55, 0.47, 0.34)
            case .black: SIMD3(0.02, 0.02, 0.02)
            case .clearOrange: SIMD3(0.82, 0.42, 0.09)
            }
        }
    }

    static func part(_ id: Int, _ x: Int, _ y: Int, hasStuds: Bool, _ color: Color, quantity: Int = 1) -> Finder.Part {
        Finder.Part(id: id, title: "\(hasStuds ? "Plate" : "Tile")  \(x) x  \(y)", mesh: mesh(x, y, hasStuds: hasStuds), color: color.rawValue, quantity: quantity, isClear: color == .clearOrange)
    }

    static func finder(_ parts: [Finder.Part]) -> Finder { Finder(parts: parts, palette: [72: (SIMD3(100, 100, 100), false), 19: (SIMD3(215, 186, 140), false), 28: (SIMD3(137, 125, 98), false), 0: (SIMD3(27, 42, 52), false), 182: (SIMD3(240, 143, 28), true)]) }

    /// A piece on the table with its studs up: the place of its middle in millimetres from the one below the camera, y away from the viewer.
    struct Piece { var part: Finder.Part, color: Color, at: SIMD2<Float>, degrees: Float, isUpsideDown = false }

    static let size = SIMD2(1200, 900)

    static func camera(distance: Float = 318) -> TableCamera { TableCamera(focal: 1387, center: SIMD2(Float(size.x), Float(size.y)) / 2, distance: distance) }

    /// The same photo with the noise that cameras add when it gets darker.
    static func noisy(_ p: Photo, seed: UInt32) -> Photo {
        var p = p, state = seed &* 2_654_435_761 | 1
        for i in p.pixels.indices {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            let v = p.pixels[i], n = Int32(state % 25) - 12
            p.pixels[i] = SIMD4(UInt8(clamping: Int32(v.x) + n), UInt8(clamping: Int32(v.y) + n), UInt8(clamping: Int32(v.z) + n), v.w)
        }
        return p
    }

    /// The same photo with dark rings on it, `radius` pixels wide.
    static func ringed(_ p: Photo, at places: [SIMD2<Float>], radius: Float) -> Photo {
        var p = p
        for c in places {
            let low = simd_max(c - radius - 2, .zero), high = simd_min(c + radius + 2, SIMD2(Float(p.width), Float(p.height)) - 1)
            for y in Int(low.y)...Int(high.y) { for x in Int(low.x)...Int(high.x) where abs(simd_distance(SIMD2(Float(x), Float(y)), c) - radius) < 1 { p.pixels[y * p.width + x] = SIMD4(90, 90, 90, 255) } }
        }
        return p
    }

    /// The same photo with something else to see wherever `place` says so, in millimetres from the point below the camera, y away from the viewer.
    static func painted(_ p: Photo, _ camera: TableCamera, _ paint: (SIMD2<Float>) -> SIMD3<Float>?) -> Photo {
        var p = p
        for y in 0..<p.height { for x in 0..<p.width {
            let q = (SIMD2(Float(x), Float(y)) + 0.5 - camera.center) * (camera.distance / camera.focal)
            guard let c = paint(SIMD2(q.x, -q.y)) else { continue }
            p.pixels[y * p.width + x] = SIMD4(UInt8(clamping: Int(c.x)), UInt8(clamping: Int(c.y)), UInt8(clamping: Int(c.z)), 255)
        } }
        return p
    }

    /// A photo as the live camera hands it over.
    static func frame(_ p: Photo) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, p.width, p.height, kCVPixelFormatType_32BGRA, nil, &made)
        guard let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess, let base = CVPixelBufferGetBaseAddress(made) else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        for y in 0..<p.height {
            let row = (base + y * CVPixelBufferGetBytesPerRow(made)).assumingMemoryBound(to: SIMD4<UInt8>.self)
            for x in 0..<p.width { let c = p.pixels[y * p.width + x]; row[x] = SIMD4(c.z, c.y, c.x, 255) }
        }
        return made
    }

    /// Where the middle of a piece shows up.
    static func pixel(_ p: Piece, _ camera: TableCamera) -> SIMD2<Float> { SIMD2(p.at.x, -p.at.y) * camera.focal / (camera.distance - 2) + camera.center }

    /// A photo from straight above; the light gets weaker to one side, and the sensor adds its noise.
    static func photo(_ pieces: [Piece], _ camera: TableCamera) -> Photo {
        let w = size.x, h = size.y
        var light = [SIMD3<Float>](repeating: SIMD3(repeating: 1), count: w * h), random = SystemRandom(seed: 5)
        for p in pieces {
            let shape = p.part.shape!, up = SIMD3<Float>(0, 0, 1)
            // The way it lies with its studs up, or else down.
            let pose = shape.poses.max { $0.turn.act(up).z * (p.isUpsideDown ? -1 : 1) < $1.turn.act(up).z * (p.isUpsideDown ? -1 : 1) }!
            let turn = simd_quatf(angle: p.degrees * .pi / 180, axis: up) * pose.turn, sun = simd_normalize(SIMD3<Float>(0.35, 0.5, 1.2))
            guard let v = PieceView(shape, Placement(turn: turn, at: SIMD3(p.at, pose.height)), Overhead(focal: camera.focal, distance: camera.distance)) else { continue }
            for y in 1..<(v.height - 1) { for x in 1..<(v.width - 1) {
                // Real bricks are a little smaller than their drawing, by about one pixel here.
                let k = y * v.width + x
                guard [k, k - 1, k + 1, k - v.width, k + v.width].allSatisfy({ v.triangles[$0] >= 0 }) else { continue }
                let q = v.corner + SIMD2(Float(x), Float(y)) + camera.center, i = Int(q.x), j = Int(q.y)
                guard i >= 0, j >= 0, i < w, j < h else { continue }
                let shade = 0.35 + 0.7 * max(0, simd_dot(turn.act(shape.normals[Int(v.triangles[k])]), sun))
                light[j * w + i] = p.color.look * shade * (v.marks[k] == 0 ? 1 : 0.6)
            } }
        }
        return Photo(width: w, height: h, pixels: light.enumerated().map { k, c in
            let v = c * (235 - 50 * Float(k % w) / Float(w)) + random.next() * 2
            return SIMD4(UInt8(max(0, min(255, v.x))), UInt8(max(0, min(255, v.y))), UInt8(max(0, min(255, v.z))), 255)
        })
    }
}
