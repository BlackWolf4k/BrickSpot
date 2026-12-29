import CoreGraphics
import Foundation

/// A single part cut out of the page, ready to compare.
struct PartPicture: Sendable {
    /// Tight crop around the part; pixels outside the mask are painted with the background colour.
    let bitmap: Bitmap
    /// True where the crop shows the part (including holes one can look through), false for background around it.
    let mask: [Bool]
    /// Position of the crop inside the page raster.
    let bounds: PixelRect
    let background: RGB

    init(bitmap source: Bitmap, mask drawn: [Bool], bounds: PixelRect, background: RGB) {
        let w = source.width, h = source.height
        // Everything not reachable from the crop's edge belongs to the part, even if it happens to look like background.
        var outside = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        func visit(_ x: Int, _ y: Int) {
            let i = y * w + x
            if !drawn[i], !outside[i] { outside[i] = true; stack.append(i) }
        }
        for x in 0..<w { visit(x, 0); visit(x, h - 1) }
        for y in 0..<h { visit(0, y); visit(w - 1, y) }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0 { visit(x - 1, y) }
            if x < w - 1 { visit(x + 1, y) }
            if y > 0 { visit(x, y - 1) }
            if y < h - 1 { visit(x, y + 1) }
        }
        var clean = source
        for i in 0..<(w * h) where outside[i] { clean.pixels[i] = background }
        bitmap = clean
        mask = outside.map { !$0 }
        self.bounds = bounds
        self.background = background
    }

    /// The part's own colour: the most common shade, ignoring outline ink unless the part itself is dark.
    var mainColor: RGB {
        var bins: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        for (i, inside) in mask.enumerated() where inside {
            let p = bitmap.pixels[i]
            let key = (Int(p.r) >> 4) << 8 | (Int(p.g) >> 4) << 4 | Int(p.b) >> 4
            var bin = bins[key] ?? (0, 0, 0, 0)
            bin.count += 1; bin.r += Int(p.r); bin.g += Int(p.g); bin.b += Int(p.b)
            bins[key] = bin
        }
        // Edge ink is close to pure black; black plastic is drawn as a visibly lighter charcoal.
        func weight(_ bin: (count: Int, r: Int, g: Int, b: Int)) -> Double {
            Double(bin.count) * (Double(bin.r + bin.g + bin.b) / Double(3 * bin.count) < 28 ? 0.25 : 1)
        }
        // Of two shades that are equally common, it is always the same one.
        guard let best = bins.max(by: { (weight($0.value), $0.key) < (weight($1.value), $1.key) })?.value, best.count > 0 else { return RGB(128, 128, 128) }
        return RGB(UInt8(best.r / best.count), UInt8(best.g / best.count), UInt8(best.b / best.count))
    }
}
