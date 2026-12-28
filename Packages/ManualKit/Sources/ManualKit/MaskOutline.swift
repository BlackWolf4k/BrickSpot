import CoreGraphics
import Foundation

/// Turns a pixel mask into smooth closed outlines.
enum MaskOutline {
    /// Path in mask pixels, y down. `inside` is only asked for pixels of the mask.
    static func path(width w: Int, height h: Int, inside: (Int, Int) -> Bool) -> CGPath {
        let path = CGMutablePath()
        guard w > 0, h > 0 else { return path }
        // One pixel of room all around, so that the edges are softened like everything else.
        let W = w + 2, H = h + 2
        var mask = [Bool](repeating: false, count: W * H)
        for y in 0..<h { for x in 0..<w where inside(x, y) { mask[(y + 1) * W + x + 1] = true } }
        let soft = PiecePainter.softened(mask, W, H)
        for line in Contour.trace(width: W, height: H, tolerance: 0.5, least: 1, { soft[$1 * W + $0] }) {
            path.addLines(between: line.map { CGPoint(x: CGFloat($0.x) - 1, y: CGFloat($0.y) - 1) })
            path.closeSubpath()
        }
        return path
    }
}
