import Foundation
import simd

/// The surface of a part in millimetres: x and y lie in the plane of the studs, z points up through them.
public struct Mesh: Sendable {
    public enum Role: UInt8, Sendable { case body, stud }

    /// Three per triangle.
    public var corners: [SIMD3<Float>] = []
    /// Colour number per triangle; 16 is the colour of the piece.
    public var colors: [Int32] = []
    public var roles: [Role] = []
    /// Sharp edges, two points each.
    public var edges: [SIMD3<Float>] = []
    /// Middle of the foot of every closed stud, and the direction it points in.
    public var studs: [(foot: SIMD3<Float>, up: SIMD3<Float>)] = []
    /// Middle of every dent below a stud, and the direction it opens to; see `withDents`.
    public var dents: [(at: SIMD3<Float>, up: SIMD3<Float>)] = []

    public init() {}

    public var triangleCount: Int { corners.count / 3 }

    /// Smallest box around the part.
    public var bounds: (low: SIMD3<Float>, high: SIMD3<Float>) {
        corners.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }
}

extension Mesh {
    /// Real pieces have a small dent under each closed stud, which the library leaves out. From below it is the only
    /// thing that tells a plate from a tile.
    public func withDents() -> Mesh {
        var out = self
        // The plate under a stud is 1.6 mm thick. Where there is a wall or solid plastic instead, nothing shows.
        let thickness: Float = 1.6, radius: Float = 1.3, depth: Float = 0.7, sides = 14
        for (foot, up) in studs {
            let ceiling = foot - up * thickness
            guard isSurface(at: ceiling, up) else { continue }
            out.dents.append((ceiling, -up))
            let a = simd_normalize(simd_cross(up, abs(up.x) < 0.8 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), b = simd_cross(up, a)
            let rim = (0...sides).map { k -> SIMD3<Float> in let t = 2 * Float.pi * Float(k) / Float(sides); return ceiling + (a * cos(t) + b * sin(t)) * radius }
            for k in 0..<sides {
                // A dent cannot be cut into the surface, so its wall stands out of it by as much; the lines are the same.
                let p = rim[k], q = rim[k + 1], low = up * depth
                out.corners += [p, q, q - low, p, q - low, p - low]
                out.colors += [16, 16]; out.roles += [.body, .body]
                out.edges += [p - low, q - low]
            }
        }
        return out
    }

    /// Whether a face of the part passes through a point, square to the given direction.
    private func isSurface(at p: SIMD3<Float>, _ n: SIMD3<Float>) -> Bool {
        for t in 0..<triangleCount {
            let a = corners[3 * t], b = corners[3 * t + 1], c = corners[3 * t + 2]
            guard abs(simd_dot(a - p, n)) < 0.06, abs(simd_dot(b - p, n)) < 0.06, abs(simd_dot(c - p, n)) < 0.06 else { continue }
            let u = simd_dot(simd_cross(b - a, p - a), n), v = simd_dot(simd_cross(c - b, p - b), n), w = simd_dot(simd_cross(a - c, p - c), n)
            if (u >= -0.01 && v >= -0.01 && w >= -0.01) || (u <= 0.01 && v <= 0.01 && w <= 0.01) { return true }
        }
        return false
    }
}

/// A picture of triangles: which one is in front at every pixel.
public struct Raster: Sendable {
    public let width: Int, height: Int
    /// Number of the triangle, -1 for none.
    public private(set) var triangle: [Int32]
    /// How near it is; larger means nearer.
    public private(set) var nearness: [Float]

    public init(width: Int, height: Int) {
        self.width = width; self.height = height
        triangle = [Int32](repeating: -1, count: width * height)
        nearness = [Float](repeating: -.infinity, count: width * height)
    }

    /// Three corners per triangle: x and y in pixels, z the nearness. The triangles are numbered in turn, unless they have `numbers` of their own.
    public mutating func draw(_ corners: [SIMD3<Float>], numbers: [Int32]? = nil) {
        let w = width, h = height
        triangle.withUnsafeMutableBufferPointer { front in nearness.withUnsafeMutableBufferPointer { near in corners.withUnsafeBufferPointer { p in
            for t in 0..<(p.count / 3) {
                let a = p[3 * t], b = p[3 * t + 1], c = p[3 * t + 2]
                let x0 = max(0, Int((min(a.x, b.x, c.x) - 0.5).rounded(.up))), x1 = min(w - 1, Int((max(a.x, b.x, c.x) - 0.5).rounded(.down)))
                let y0 = max(0, Int((min(a.y, b.y, c.y) - 0.5).rounded(.up))), y1 = min(h - 1, Int((max(a.y, b.y, c.y) - 0.5).rounded(.down)))
                guard x0 <= x1, y0 <= y1 else { continue }
                let number = numbers?[t] ?? Int32(t)
                let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                guard abs(area) > 1e-9 else { continue }
                // Weights of b and c change by the same amount from pixel to pixel.
                let ux = (c.y - a.y) / area, uy = -(c.x - a.x) / area, vx = -(b.y - a.y) / area, vy = (b.x - a.x) / area
                let zx = ux * (b.z - a.z) + vx * (c.z - a.z), slack: Float = 1e-4
                for y in y0...y1 {
                    let py = Float(y) + 0.5 - a.y, px = Float(x0) + 0.5 - a.x
                    var u = ux * px + uy * py, v = vx * px + vy * py, z = a.z + u * (b.z - a.z) + v * (c.z - a.z), i = y * w + x0
                    for _ in x0...x1 {
                        if u >= -slack, v >= -slack, u + v <= 1 + slack, z > near[i] { near[i] = z; front[i] = number }
                        u += ux; v += vx; z += zx; i += 1
                    }
                }
            }
        } } }
    }
}
