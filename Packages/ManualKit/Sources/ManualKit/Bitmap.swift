import CoreGraphics
import Foundation

public struct RGB: Codable, Sendable, Hashable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }

    @inline(__always) func distance(to o: RGB) -> Int {
        abs(Int(r) - Int(o.r)) + abs(Int(g) - Int(o.g)) + abs(Int(b) - Int(o.b))
    }
    var luma: Int { (Int(r) * 54 + Int(g) * 183 + Int(b) * 19) >> 8 }
}

/// An sRGB pixel buffer; row 0 is the top of the picture.
public struct Bitmap: Sendable {
    public let width: Int
    public let height: Int
    var pixels: [RGB]

    init(width: Int, height: Int, fill: RGB) {
        self.width = width
        self.height = height
        pixels = [RGB](repeating: fill, count: width * height)
    }

    public init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var raw = [UInt8](repeating: 255, count: w * h * 4)
        let drawn = raw.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        pixels = (0..<(w * h)).map { RGB(raw[$0 * 4], raw[$0 * 4 + 1], raw[$0 * 4 + 2]) }
    }

    @inline(__always) subscript(x: Int, y: Int) -> RGB {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    func cropped(to r: PixelRect) -> Bitmap {
        var out = Bitmap(width: r.width, height: r.height, fill: RGB(0, 0, 0))
        for y in 0..<r.height { for x in 0..<r.width { out[x, y] = self[r.x + x, r.y + y] } }
        return out
    }

    /// Area-averaging resize; good for shrinking line art.
    func resized(width w: Int, height h: Int) -> Bitmap {
        guard w != width || h != height else { return self }
        var out = Bitmap(width: w, height: h, fill: RGB(0, 0, 0))
        let sx = Double(width) / Double(w), sy = Double(height) / Double(h)
        for y in 0..<h {
            let y0 = Double(y) * sy, y1 = min(Double(height), y0 + sy)
            for x in 0..<w {
                let x0 = Double(x) * sx, x1 = min(Double(width), x0 + sx)
                var r = 0.0, g = 0.0, b = 0.0, total = 0.0
                var yy = Int(y0)
                while Double(yy) < y1, yy < height {
                    let wy = min(y1, Double(yy + 1)) - max(y0, Double(yy))
                    var xx = Int(x0)
                    while Double(xx) < x1, xx < width {
                        let weight = wy * (min(x1, Double(xx + 1)) - max(x0, Double(xx)))
                        let p = self[xx, yy]
                        r += Double(p.r) * weight; g += Double(p.g) * weight; b += Double(p.b) * weight
                        total += weight
                        xx += 1
                    }
                    yy += 1
                }
                if total > 0 { out[x, y] = RGB(UInt8(r / total + 0.5), UInt8(g / total + 0.5), UInt8(b / total + 0.5)) }
            }
        }
        return out
    }

    /// The most common colour along the outer edge.
    var borderColor: RGB {
        var counts: [RGB: Int] = [:]
        for x in 0..<width { counts[self[x, 0], default: 0] += 1; counts[self[x, height - 1], default: 0] += 1 }
        for y in 0..<height { counts[self[0, y], default: 0] += 1; counts[self[width - 1, y], default: 0] += 1 }
        return counts.max { $0.value < $1.value }?.key ?? RGB(255, 255, 255)
    }

    public func cgImage() -> CGImage? {
        var raw = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { raw[i * 4] = pixels[i].r; raw[i * 4 + 1] = pixels[i].g; raw[i * 4 + 2] = pixels[i].b }
        guard let provider = CGDataProvider(data: Data(raw) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Integer rectangle in bitmap pixels, origin top-left.
public struct PixelRect: Codable, Sendable, Hashable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
    var maxX: Int { x + width }
    var maxY: Int { y + height }
    var area: Int { width * height }
    func union(_ o: PixelRect) -> PixelRect { let l = min(x, o.x), t = min(y, o.y); return PixelRect(x: l, y: t, width: max(maxX, o.maxX) - l, height: max(maxY, o.maxY) - t) }
    /// Distance between the closest edges; 0 when they touch or overlap.
    func gap(to o: PixelRect) -> Int { max(0, o.x - maxX, x - o.maxX) + max(0, o.y - maxY, y - o.maxY) }
}
