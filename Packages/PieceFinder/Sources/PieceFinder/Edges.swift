import Foundation
import simd

/// Where the picture changes, how much, and in which direction.
struct EdgeMap: Sendable {
    let width: Int, height: Int
    /// Change per pixel in doublings of brightness, in the colour channel that changes most.
    let strength: [Float]
    /// Unit vector towards the brighter side.
    let direction: [SIMD2<Float>]

    init(_ s: TableScene) {
        let w = s.width, h = s.height
        width = w; height = h
        // Dark plastic shows its edges by small differences, so brightness is taken in doublings.
        var tones = [SIMD4<Float>](repeating: .zero, count: w * h)
        Parallel.rows(h, &tones, w) { y, row in
            for x in 0..<w { let c = s.colors[y * w + x]; row[x] = SIMD4(TableScene.tone(c.x), TableScene.tone(c.y), TableScene.tone(c.z), 0) }
        }
        let source = tones
        // A little softer against the noise of the camera.
        Parallel.rows(h, &tones, w) { y, row in
            let up = max(0, y - 1) * w, mid = y * w, down = min(h - 1, y + 1) * w
            source.withUnsafeBufferPointer { a in
                for x in 0..<w {
                    let l = max(0, x - 1), r = min(w - 1, x + 1)
                    let top = a[up + l] + 2 * a[up + x] + a[up + r], bottom = a[down + l] + 2 * a[down + x] + a[down + r]
                    row[x] = (top + bottom + 2 * (a[mid + l] + 2 * a[mid + x] + a[mid + r])) / 16
                }
            }
        }
        let soft = tones
        var out = [SIMD3<Float>](repeating: .zero, count: w * h)
        Parallel.rows(h, &out, w) { y, row in
            let up = max(0, y - 1) * w, mid = y * w, down = min(h - 1, y + 1) * w
            soft.withUnsafeBufferPointer { a in
                for x in 0..<w {
                    let l = max(0, x - 1), r = min(w - 1, x + 1)
                    let gx = (a[mid + r] - a[mid + l]) * 0.5, gy = (a[down + x] - a[up + x]) * 0.5, m = gx * gx + gy * gy
                    let k = m.x >= m.y ? (m.x >= m.z ? 0 : 2) : (m.y >= m.z ? 1 : 2), size = sqrt(m[k])
                    row[x] = size > 1e-6 ? SIMD3(gx[k] / size, gy[k] / size, size) : SIMD3(1, 0, 0)
                }
            }
        }
        strength = out.map(\.z)
        direction = out.map { SIMD2($0.x, $0.y) }
    }
}

extension Parallel {
    /// Fills an array row by row on all cores.
    static func rows<T: Sendable>(_ count: Int, _ out: inout [T], _ width: Int, _ body: @Sendable (Int, UnsafeMutablePointer<T>) -> Void) {
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: count) { body($0, base + $0 * width) }
        }
    }
}
