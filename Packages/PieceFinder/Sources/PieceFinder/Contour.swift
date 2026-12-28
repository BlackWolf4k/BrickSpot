import Foundation
import simd

enum Contour {
    /// Lines around the covered area, clockwise as seen; the largest first. Holes are left out.
    static func around(_ covered: (Int, Int) -> Bool, width w: Int, height h: Int) -> [[SIMD2<Float>]] {
        var isDone = [Bool](repeating: false, count: w * h), out: [[SIMD2<Float>]] = []
        func isIn(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && covered(x, y) }
        for y in 0..<h { for x in 0..<w where !isDone[y * w + x] && isIn(x, y) {
            // Everything that hangs together with this pixel is dealt with at once.
            var stack = [SIMD2(x, y)]
            isDone[y * w + x] = true
            while let p = stack.popLast() {
                for d in [SIMD2(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)] {
                    let q = p &+ d
                    if isIn(q.x, q.y), !isDone[q.y * w + q.x] { isDone[q.y * w + q.x] = true; stack.append(q) }
                }
            }
            // The first pixel found is the topmost, so its upper side is on the outer rim. Walk along the rim with the piece on the right.
            var line: [SIMD2<Float>] = [], at = SIMD2(x, y), step = SIMD2(1, 0)
            repeat {
                line.append(SIMD2(Float(at.x), Float(at.y)))
                at = at &+ step
                // The two pixels ahead, left and right of the way.
                let right = SIMD2(-step.y, step.x)
                func pixel(_ side: Int) -> Bool {
                    let sx = step.x + side * right.x, sy = step.y + side * right.y
                    return isIn(at.x + (sx > 0 ? 0 : -1), at.y + (sy > 0 ? 0 : -1))
                }
                if pixel(-1) { step = SIMD2(step.y, -step.x) } else if !pixel(1) { step = right }
            } while !(at == SIMD2(x, y) && step == SIMD2(1, 0)) && line.count < 4 * w * h
            out.append(line)
        } }
        return out.sorted { abs(area($0)) > abs(area($1)) }
    }

    /// Whether a line around something runs around `p`, by the even-odd rule.
    static func contains(_ line: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool {
        guard var b = line.last else { return false }
        var isIn = false
        for a in line {
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isIn.toggle() }
            b = a
        }
        return isIn
    }

    static func area(_ p: [SIMD2<Float>]) -> Float {
        p.indices.reduce(0) { s, i in let a = p[i], b = p[(i + 1) % p.count]; return s + (a.x * b.y - b.x * a.y) / 2 }
    }

    /// Straight lines instead of the steps between pixels.
    static func smooth(_ p: [SIMD2<Float>], within d: Float = 0.9) -> [SIMD2<Float>] {
        guard p.count > 8 else { return p }
        // The middles of the steps lie on the true line.
        let m = p.indices.map { (p[$0] + p[($0 + 1) % p.count]) / 2 }
        let far = m.indices.max { simd_distance(m[$0], m[0]) < simd_distance(m[$1], m[0]) }!
        func thin(_ a: Int, _ b: Int) -> [Int] {
            guard b > a + 1 else { return [] }
            let s = m[a], e = m[b % m.count] - s, length = max(1e-6, simd_length(e))
            var worst: Float = 0, k = a
            for i in (a + 1)..<b { let v = m[i] - s, o = abs(v.x * e.y - v.y * e.x) / length; if o > worst { worst = o; k = i } }
            return worst > d ? thin(a, k) + [k] + thin(k, b) : []
        }
        return ([0] + thin(0, far) + [far] + thin(far, m.count)).map { m[$0] }
    }
}
