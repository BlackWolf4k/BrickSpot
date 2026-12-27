import CoreGraphics
import Foundation

/// Turns a pixel mask into smooth closed outlines.
enum MaskOutline {
    /// Path in mask pixels, y down. `inside` is only asked for pixels of the mask.
    static func path(width w: Int, height h: Int, inside: (Int, Int) -> Bool) -> CGPath {
        // Every border between an inside and an outside pixel is a unit edge that keeps the inside on its right.
        let stride = w + 1
        var next = [[Int32]](repeating: [], count: stride * (h + 1))
        func filled(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && inside(x, y) }
        func add(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) { next[y0 * stride + x0].append(Int32(y1 * stride + x1)) }
        for y in 0..<h { for x in 0..<w where inside(x, y) {
            if !filled(x, y - 1) { add(x, y, x + 1, y) }
            if !filled(x + 1, y) { add(x + 1, y, x + 1, y + 1) }
            if !filled(x, y + 1) { add(x + 1, y + 1, x, y + 1) }
            if !filled(x - 1, y) { add(x, y + 1, x, y) }
        } }
        let path = CGMutablePath()
        for start in next.indices {
            while let first = next[start].popLast() {
                var loop = [start], at = Int(first), from = start
                while at != start {
                    loop.append(at)
                    // Where two loops touch in a corner, turn right to stay on the same one.
                    let options = next[at]
                    guard !options.isEmpty else { break }
                    var pick = 0
                    if options.count > 1 {
                        let dx = at % stride - from % stride, dy = at / stride - from / stride
                        pick = options.firstIndex { Int($0) % stride - at % stride == -dy && Int($0) / stride - at / stride == dx } ?? 0
                    }
                    from = at
                    at = Int(next[at].remove(at: pick))
                }
                append(loop.map { SIMD2(Double($0 % stride), Double($0 / stride)) }, to: path)
            }
        }
        return path
    }

    /// A running average melts the pixel stairs into straight, slanted lines.
    private static func append(_ loop: [SIMD2<Double>], to path: CGMutablePath) {
        let n = loop.count
        guard n >= 4 else { return }
        let reach = n < 12 ? 1 : n < 40 ? 2 : 3
        var smooth = loop
        for _ in 0..<2 {
            let source = smooth
            for i in 0..<n {
                var sum = SIMD2<Double>.zero
                for k in -reach...reach { sum += source[(i + k + n) % n] }
                smooth[i] = sum / Double(2 * reach + 1)
            }
        }
        path.addLines(between: smooth.map { CGPoint(x: $0.x, y: $0.y) })
        path.closeSubpath()
    }
}
