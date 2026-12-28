import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import simd

/// A colour picture, row by row from the top.
public struct Photo: Sendable {
    public let width: Int, height: Int
    /// Red, green, blue, and one byte that is not used.
    public var pixels: [SIMD4<UInt8>]
    /// Focal length of the lens, as if for 35 mm film, if the file says so.
    public private(set) var equivalentFocal: Float?

    public init(width: Int, height: Int, pixels: [SIMD4<UInt8>]) { self.width = width; self.height = height; self.pixels = pixels }

    /// Reads an image file, such as a photo from the camera, the right way up.
    public init?(file: Data) {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image)
        let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], exif = details?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        equivalentFocal = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber).map(\.floatValue)
    }

    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(file: data)
    }

    public init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        let isDrawn = out.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard isDrawn else { return nil }
        self.init(width: w, height: h, pixels: out)
    }

    /// A frame of the live picture in the usual BGRA layout.
    public init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        out.withUnsafeMutableBufferPointer { out in
            for y in 0..<h {
                let line = (base + y * row).assumingMemoryBound(to: SIMD4<UInt8>.self)
                for x in 0..<w { let p = line[x]; out[y * w + x] = SIMD4(p.z, p.y, p.x, 255) }
            }
        }
        self.init(width: w, height: h, pixels: out)
    }

    /// A quarter of a frame, from the top left to the bottom right, at half the size.
    init?(_ buffer: CVPixelBuffer, quarter k: Int) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer) / 4, h = CVPixelBufferGetHeight(buffer) / 4, row = CVPixelBufferGetBytesPerRow(buffer), x0 = k % 2 * 2 * w, y0 = k / 2 * 2 * h
        var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        out.withUnsafeMutableBufferPointer { out in
            for y in 0..<h {
                let a = (base + (y0 + 2 * y) * row).assumingMemoryBound(to: SIMD4<UInt8>.self), b = (base + (y0 + 2 * y + 1) * row).assumingMemoryBound(to: SIMD4<UInt8>.self)
                for x in 0..<w {
                    let i = x0 + 2 * x, s = SIMD4<UInt16>(truncatingIfNeeded: a[i]) &+ SIMD4<UInt16>(truncatingIfNeeded: a[i + 1]) &+ SIMD4<UInt16>(truncatingIfNeeded: b[i]) &+ SIMD4<UInt16>(truncatingIfNeeded: b[i + 1])
                    let p = SIMD4<UInt8>(truncatingIfNeeded: (s &+ 2) &>> 2)
                    out[y * w + x] = SIMD4(p.z, p.y, p.x, 255)
                }
            }
        }
        self.init(width: w, height: h, pixels: out)
    }

    public func image() -> CGImage? {
        pixels.withUnsafeBytes { raw in
            CGDataProvider(data: Data(raw) as CFData).flatMap {
                CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            }
        }
    }

    /// Nothing in the picture has a sharp edge. With bricks in sight, at least one pixel in twenty lies next to one.
    public var isBlurred: Bool {
        var edges = 0, all = 0
        pixels.withUnsafeBufferPointer { p in
            for y in stride(from: 0, to: height, by: 8) { for i in (y * width)..<max(y * width, (y + 1) * width - 2) {
                all += 1
                if abs(Int(p[i].y) - Int(p[i + 2].y)) > 12 { edges += 1 }
            } }
        }
        return edges * 1000 < all
    }

    /// Every pixel is the average of a 2 × 2 block.
    func halved() -> Photo {
        let w = width / 2, h = height / 2
        var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        pixels.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { out in
            for y in 0..<h { for x in 0..<w {
                let i = 2 * y * width + 2 * x
                let s = SIMD4<UInt16>(truncatingIfNeeded: p[i]) &+ SIMD4<UInt16>(truncatingIfNeeded: p[i + 1]) &+ SIMD4<UInt16>(truncatingIfNeeded: p[i + width]) &+ SIMD4<UInt16>(truncatingIfNeeded: p[i + width + 1])
                out[y * w + x] = SIMD4<UInt8>(truncatingIfNeeded: (s &+ 2) &>> 2)
            } }
        } }
        return Photo(width: w, height: h, pixels: out)
    }
}

/// One number per pixel.
struct Plane: Sendable {
    let width: Int, height: Int
    var values: [Float]

    init(width: Int, height: Int, values: [Float]) { self.width = width; self.height = height; self.values = values }
    init(width: Int, height: Int, fill: Float = 0) { self.init(width: width, height: height, values: [Float](repeating: fill, count: width * height)) }

    subscript(x: Int, y: Int) -> Float { get { values[y * width + x] } set { values[y * width + x] = newValue } }

    /// Between pixels; the middle of the first pixel is at (0.5, 0.5).
    func at(_ p: SIMD2<Float>) -> Float {
        let x = min(Float(width) - 1.001, max(0, p.x - 0.5)), y = min(Float(height) - 1.001, max(0, p.y - 0.5)), i = Int(x), j = Int(y), fx = x - Float(i), fy = y - Float(j), k = j * width + i
        return (values[k] * (1 - fx) + values[k + 1] * fx) * (1 - fy) + (values[k + width] * (1 - fx) + values[k + width + 1] * fx) * fy
    }

    /// Softens with the weights 1 2 1, `times` over.
    func softened(_ times: Int = 1) -> Plane {
        var a = values, b = values
        let w = width, h = height
        for _ in 0..<times {
            a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in
                for y in 0..<h {
                    let r = y * w
                    b[r] = (3 * a[r] + a[r + 1]) / 4; b[r + w - 1] = (3 * a[r + w - 1] + a[r + w - 2]) / 4
                    for x in 1..<(w - 1) { b[r + x] = (a[r + x - 1] + 2 * a[r + x] + a[r + x + 1]) * 0.25 }
                }
                for y in 0..<h {
                    let r = y * w, up = max(0, y - 1) * w, down = min(h - 1, y + 1) * w
                    for x in 0..<w { a[r + x] = (b[up + x] + 2 * b[r + x] + b[down + x]) * 0.25 }
                }
            } }
        }
        return Plane(width: w, height: h, values: a)
    }
}

enum Parallel {
    /// Runs `body` for 0..<count on all cores and collects the results in order.
    static func map<T: Sendable>(_ count: Int, _ body: @Sendable (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: count) { buffer, n in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: count) { (base + $0).initialize(to: body($0)) }
            n = count
        }
    }
}
