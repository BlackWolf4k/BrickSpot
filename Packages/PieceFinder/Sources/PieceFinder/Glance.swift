import CoreVideo
import Foundation
import simd

/// A tiny version of a frame, to notice when something on the table changes.
public struct Glance: Sendable, Equatable {
    public static let columns = 64, rows = 48

    /// Average brightness of every cell, on a scale where equal steps look equal.
    private let tones: [Float]
    /// 0 is black, 1 is white.
    public let brightness: Float

    public init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        self.init(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)) { x, y in
            let p = (base + y * row).assumingMemoryBound(to: SIMD4<UInt8>.self)[x]
            return Float(p.z) * 0.3 + Float(p.y) * 0.59 + Float(p.x) * 0.11
        }
    }

    public init(_ p: Photo) {
        self.init(width: p.width, height: p.height) { x, y in let c = p.pixels[y * p.width + x]; return Float(c.x) * 0.3 + Float(c.y) * 0.59 + Float(c.z) * 0.11 }
    }

    private init(width: Int, height: Int, _ light: (Int, Int) -> Float) {
        var out: [Float] = [], sum: Float = 0
        out.reserveCapacity(Self.columns * Self.rows)
        for j in 0..<Self.rows { for i in 0..<Self.columns {
            let x0 = i * width / Self.columns, x1 = (i + 1) * width / Self.columns, y0 = j * height / Self.rows, y1 = (j + 1) * height / Self.rows
            var s: Float = 0, n: Float = 0
            for y in stride(from: y0, to: y1, by: 3) { for x in stride(from: x0, to: x1, by: 3) { s += light(x, y); n += 1 } }
            let v = s / max(1, n) / 255
            sum += v
            out.append(TableScene.tone(v))
        } }
        tones = out
        brightness = sum / Float(out.count)
    }

    /// The cells that look different from before, not counting that everything got lighter or darker.
    public func changes(since other: Glance) -> [Bool] {
        let d = zip(tones, other.tones).map { $0 - $1 }, shift = d.sorted()[d.count / 2]
        return d.map { abs($0 - shift) > 0.16 }
    }

    /// Whether most of what there was to be seen has left its place, as when the camera is moved, even if only a few pieces lie there.
    public func hasMoved(since other: Glance) -> Bool {
        let w = Self.columns, h = Self.rows, changes = changes(since: other)
        let there = changes.indices.filter { i in
            // Darker than the table around it.
            var most = -Float.infinity
            for y in max(0, i / w - 6)...min(h - 1, i / w + 6) { for x in max(0, i % w - 6)...min(w - 1, i % w + 6) { most = max(most, other.tones[y * w + x]) } }
            return other.tones[i] < most - 0.3
        }
        return there.count > 5 && there.count { changes[$0] } * 5 > there.count * 3
    }

    /// The cells whose middle lies within an outline given in the unit square; if it is smaller than a cell, the one below its middle.
    fileprivate static func cells(within outline: [SIMD2<Float>]) -> [Int] {
        var out: [Int] = []
        for j in 0..<rows { for i in 0..<columns where Contour.contains(outline, SIMD2((Float(i) + 0.5) / Float(columns), (Float(j) + 0.5) / Float(rows))) { out.append(j * columns + i) } }
        guard out.isEmpty else { return out }
        let m = outline.reduce(.zero, +) / Float(outline.count)
        return [min(rows - 1, max(0, Int(m.y * Float(rows)))) * columns + min(columns - 1, max(0, Int(m.x * Float(columns))))]
    }
}

extension Array where Element == Bool {
    /// Share of the cells of a `Glance` that are set, all over or within an outline given in the unit square.
    public func share(within outline: [SIMD2<Float>]? = nil) -> Float {
        guard let outline, outline.count > 2 else { return Float(count { $0 }) / Float(Swift.max(1, count)) }
        let cells = Glance.cells(within: outline)
        return Float(cells.count { self[$0] }) / Float(cells.count)
    }

    /// Whether the cell at a place is set, which is a share of the picture.
    func isSet(at p: SIMD2<Float>) -> Bool {
        let x = Int(p.x * Float(Glance.columns)), y = Int(p.y * Float(Glance.rows))
        return p.x >= 0 && p.y >= 0 && x < Glance.columns && y < Glance.rows && self[y * Glance.columns + x]
    }

    /// Whether so much has changed within an outline that something else lies there now.
    public func isOther(within outline: [SIMD2<Float>]) -> Bool { share(within: outline) > 0.4 }

    /// Share of all cells that are set and lie in none of the outlines.
    public func share(outside outlines: [[SIMD2<Float>]]) -> Float {
        var rest = self
        for o in outlines where o.count > 2 { for i in Glance.cells(within: o) { rest[i] = false } }
        return rest.share()
    }

    /// Nearly every part of the picture looks different, as when the camera is moved. Even both arms leave more of it as it was.
    public var isAllOver: Bool {
        guard count == Glance.columns * Glance.rows else { return false }
        var fields = [Int](repeating: 0, count: 12)
        for i in indices where self[i] { fields[i / Glance.columns * 3 / Glance.rows * 4 + i % Glance.columns * 4 / Glance.columns] += 1 }
        return fields.count { $0 > count / 12 / 32 } > 8
    }

    /// Something large reaches in from the rim of the picture, most likely an arm.
    public var reachesIn: Bool {
        let w = Glance.columns, h = Glance.rows
        guard count == w * h else { return false }
        var isFound = [Bool](repeating: false, count: count), queue: [Int] = []
        for i in indices where self[i] && (i % w == 0 || i % w == w - 1 || i / w == 0 || i / w == h - 1) { isFound[i] = true; queue.append(i) }
        var head = 0
        while head < queue.count {
            let i = queue[head], x = i % w, y = i / w
            head += 1
            for (a, b) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where a >= 0 && b >= 0 && a < w && b < h && self[b * w + a] && !isFound[b * w + a] { isFound[b * w + a] = true; queue.append(b * w + a) }
        }
        return queue.count > count / 40
    }
}
