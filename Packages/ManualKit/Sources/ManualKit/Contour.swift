import Foundation
import simd

/// Turns a field of numbers into outlines with sub-pixel accuracy.
enum Contour {
    /// Closed lines around everything above one half; values belong to the middles of the pixels, and outside the field there is nothing. y points down.
    static func trace(width w: Int, height h: Int, tolerance: Float = 0.3, least: Float = 6, _ field: (Int, Int) -> Float) -> [[SIMD2<Float>]] {
        guard w > 0, h > 0 else { return [] }
        // With a border of zeros every line is closed.
        let W = w + 2, H = h + 2
        var v = [Float](repeating: 0, count: W * H)
        for y in 0..<h { for x in 0..<w { v[(y + 1) * W + x + 1] = field(x, y) } }
        // Lines cross the sides of the squares between four pixel middles. A side is known by its first corner and direction.
        let limit: Float = 0.5
        var next = [Int32: Int32]()
        next.reserveCapacity(4 * (w + h))
        @inline(__always) func right(_ x: Int, _ y: Int) -> Int32 { Int32(2 * (y * W + x)) }
        @inline(__always) func down(_ x: Int, _ y: Int) -> Int32 { Int32(2 * (y * W + x) + 1) }
        for y in 0..<(H - 1) { for x in 0..<(W - 1) {
            let i = y * W + x, a = v[i], b = v[i + 1], c = v[i + W + 1], d = v[i + W]
            let code = (a > limit ? 1 : 0) | (b > limit ? 2 : 0) | (c > limit ? 4 : 0) | (d > limit ? 8 : 0)
            guard code != 0, code != 15 else { continue }
            let top = right(x, y), bottom = right(x, y + 1), left = down(x, y), east = down(x + 1, y)
            // What is inside stays on the right of the line.
            switch code {
            case 1: next[left] = top
            case 2: next[top] = east
            case 3: next[left] = east
            case 4: next[east] = bottom
            case 5: if a + b + c + d > 4 * limit { next[left] = bottom; next[east] = top } else { next[left] = top; next[east] = bottom }
            case 6: next[top] = bottom
            case 7: next[left] = bottom
            case 8: next[bottom] = left
            case 9: next[bottom] = top
            case 10: if a + b + c + d > 4 * limit { next[top] = left; next[bottom] = east } else { next[top] = east; next[bottom] = left }
            case 11: next[bottom] = east
            case 12: next[east] = left
            case 13: next[east] = top
            default: next[top] = left
            }
        } }
        func place(_ e: Int32) -> SIMD2<Float> {
            let i = Int(e) / 2, x = i % W, y = i / W, j = e % 2 == 0 ? i + 1 : i + W, t = (limit - v[i]) / (v[j] - v[i])
            // Middles of pixels lie at one half, and the border adds one.
            return SIMD2(Float(x) - 0.5, Float(y) - 0.5) + (e % 2 == 0 ? SIMD2(t, 0) : SIMD2(0, t))
        }
        var out: [[SIMD2<Float>]] = []
        for start in next.keys.sorted() {
            guard next[start] != nil else { continue }
            var loop: [SIMD2<Float>] = [], at = start
            while let to = next.removeValue(forKey: at) { loop.append(place(at)); at = to }
            guard loop.count > 3, abs(area(loop)) >= least else { continue }
            let simple = simplified(loop, tolerance)
            if simple.count > 2 { out.append(simple) }
        }
        return out
    }

    static func area(_ p: [SIMD2<Float>]) -> Float {
        var sum: Float = 0
        for i in p.indices { let a = p[i], b = p[(i + 1) % p.count]; sum += a.x * b.y - a.y * b.x }
        return sum / 2
    }

    /// Leaves out points that lie on a straight line between others.
    static func simplified(_ p: [SIMD2<Float>], _ tolerance: Float) -> [SIMD2<Float>] {
        guard p.count > 4 else { return p }
        // Start at a corner: the point farthest from the middle, and the one farthest from that.
        let middle = p.reduce(.zero, +) / Float(p.count), first = p.indices.max { simd_distance_squared(p[$0], middle) < simd_distance_squared(p[$1], middle) }!
        let q = Array(p[first...] + p[..<first]) + [p[first]]
        let far = q.indices.max { simd_distance_squared(q[$0], q[0]) < simd_distance_squared(q[$1], q[0]) }!
        var keep = [Bool](repeating: false, count: q.count)
        keep[0] = true; keep[far] = true; keep[q.count - 1] = true
        var open = [(0, far), (far, q.count - 1)]
        while let (a, b) = open.popLast() {
            guard b > a + 1 else { continue }
            let d = q[b] - q[a], length = simd_length(d)
            var worst: Float = 0, at = a
            for i in (a + 1)..<b {
                let e = q[i] - q[a], off = length > 1e-4 ? abs(d.x * e.y - d.y * e.x) / length : simd_length(e)
                if off > worst { worst = off; at = i }
            }
            if worst > tolerance { keep[at] = true; open.append((a, at)); open.append((at, b)) }
        }
        return q.indices.dropLast().filter { keep[$0] }.map { q[$0] }
    }

    /// Outlines as whole eighths of a pixel, for saving.
    static func packed(_ loops: [[SIMD2<Float>]]) -> Data {
        var out: [Int16] = []
        for l in loops where l.count > 2 && l.count < Int(Int16.max) {
            out.append(Int16(l.count))
            for p in l { out.append(Int16(max(-32000, min(32000, (p.x * 8).rounded())))); out.append(Int16(max(-32000, min(32000, (p.y * 8).rounded())))) }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    static func unpacked(_ data: Data) -> [[SIMD2<Float>]] {
        let v = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        var out: [[SIMD2<Float>]] = [], i = 0
        while i < v.count {
            let n = Int(v[i])
            guard n > 0, i + 2 * n < v.count else { break }
            out.append((0..<n).map { SIMD2(Float(v[i + 1 + 2 * $0]), Float(v[i + 2 + 2 * $0])) / 8 })
            i += 1 + 2 * n
        }
        return out
    }
}
