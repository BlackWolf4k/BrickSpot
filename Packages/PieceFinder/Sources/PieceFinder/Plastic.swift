import Foundation
import simd

/// How plastic of each colour looks next to the white table, and how surely a pixel belongs to it.
public struct Plastic: Sendable {
    public enum Light: Sendable { case room, flash }

    /// Doublings of brightness for red, green and blue, on a surface facing up.
    let looks: [Int: SIMD3<Float>]
    let isClear: Set<Int>
    /// Not seen on a table yet, only known from the palette.
    let isGuessed: Set<Int>
    /// How often each colour is to be expected; 0.5 is left for the table.
    private let shares: [Int: Float]

    /// `colors` are the colours that may lie on the table, with their number of pieces.
    public init(colors: [Int: Int], palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)], light: Light) {
        // Seen with an iPhone 14, in sRGB relative to the table.
        let seen: [Int: SIMD3<Float>] = light == .flash
            ? [0: SIMD3(0.03, 0.03, 0.03), 72: SIMD3(0.27, 0.29, 0.31), 71: SIMD3(0.65, 0.67, 0.68), 28: SIMD3(0.54, 0.46, 0.31), 84: SIMD3(0.64, 0.41, 0.20), 19: SIMD3(0.98, 0.88, 0.64), 25: SIMD3(1.05, 0.62, 0.25)]
            : [0: SIMD3(0.08, 0.08, 0.08), 72: SIMD3(0.43, 0.45, 0.47), 71: SIMD3(0.94, 0.94, 0.95), 28: SIMD3(0.74, 0.63, 0.45), 84: SIMD3(0.84, 0.55, 0.30), 19: SIMD3(1.10, 0.98, 0.70), 25: SIMD3(1.24, 0.65, 0.16)]
        // Palette value and what the camera makes of it.
        let curve: [SIMD2<Float>] = light == .flash
            ? [SIMD2(0, 0), SIMD2(0.11, 0.02), SIMD2(0.33, 0.2), SIMD2(0.39, 0.29), SIMD2(0.49, 0.44), SIMD2(0.55, 0.56), SIMD2(0.6, 0.65), SIMD2(0.73, 0.86), SIMD2(0.84, 0.98), SIMD2(1, 1.1)]
            : [SIMD2(0, 0.02), SIMD2(0.11, 0.07), SIMD2(0.33, 0.31), SIMD2(0.39, 0.44), SIMD2(0.49, 0.58), SIMD2(0.55, 0.72), SIMD2(0.6, 0.86), SIMD2(0.73, 0.97), SIMD2(0.84, 1.08), SIMD2(1, 1.2)]
        func through(_ v: Float) -> Float {
            let k = max(1, curve.firstIndex { $0.x >= v } ?? curve.count - 1), a = curve[k - 1], b = curve[k]
            return a.y + (b.y - a.y) * (v - a.x) / (b.x - a.x)
        }
        var looks: [Int: SIMD3<Float>] = [:], clear = Set<Int>(), guessed = Set<Int>()
        for c in colors.keys {
            let known = palette[c]
            guard var v = seen[c] ?? known.map({ p in SIMD3(through(p.rgb.x / 255), through(p.rgb.y / 255), through(p.rgb.z / 255)) }) else { continue }
            if seen[c] == nil {
                guessed.insert(c)
                // Even in the strongest colours the dark channels are never quite dark.
                v = simd_max(v, SIMD3(repeating: 0.2 * v.max()))
            }
            // The white table shines through clear plastic, which makes its colour glow.
            if known?.isClear == true { clear.insert(c); v /= max(0.5, v.max()) }
            looks[c] = SIMD3(TableScene.tone(v.x), TableScene.tone(v.y), TableScene.tone(v.z))
        }
        let total = Float(max(1, colors.values.reduce(0, +)))
        self.looks = looks; isClear = clear; isGuessed = guessed
        shares = colors.mapValues { 0.5 * (0.5 * Float($0) / total + 0.5 / Float(colors.count)) }
    }

    /// Chance of seeing `tone` on plastic that looks like `look`: a little lighter or darker, in shade, or with a reflection.
    private func chance(_ tone: SIMD3<Float>, _ color: Int) -> Float {
        guard let look = looks[color] else { return 0.002 }
        let clear = isClear.contains(color), isGuessed = isGuessed.contains(color)
        let d = tone - look, shift = (d.x + d.y + d.z) / 3, r = d - shift, width: Float = isGuessed ? 0.35 : 0.14, spread: Float = isGuessed ? 0.4 : 0.24
        let tint = exp(-simd_length_squared(r) / (2 * width * width)) / (width * width)
        var level = 0.62 * exp(-shift * shift / (2 * spread * spread)) / (spread * 2.5066)
        // Clear plastic lets the light through and throws hardly any shade on itself.
        let deepest: Float = clear ? -0.6 : -1.6
        if shift < 0, shift > deepest { level += 0.28 / 1.6 * (shift > -1.2 ? 1.14 : 1.14 * (shift + 1.6) / 0.4) }
        if shift > 0, shift < 1.4 { level += 0.10 / 1.4 }
        return tint * level + 0.002
    }

    static let bins = 32, low = TableScene.tone(0), high = TableScene.tone(1.3)

    @inline(__always) static func bin(_ v: Float) -> Int { let k = Int((TableScene.tone(v) - low) * (Float(bins) / (high - low))); return max(0, min(bins - 1, k)) }
    @inline(__always) static func index(_ c: SIMD3<Float>) -> Int { (bin(c.x) * bins + bin(c.y)) * bins + bin(c.z) }

    /// For every kind of pixel, how much it speaks for the colour rather than for anything else: positive for, negative against.
    public func evidence(for color: Int) -> [Float] {
        guard looks[color] != nil else { return [Float](repeating: 0, count: Self.bins * Self.bins * Self.bins) }
        let table = SIMD3<Float>(repeating: TableScene.tone(1)), step = (Self.high - Self.low) / Float(Self.bins), n = Self.bins
        let others = looks.keys.map { ($0, shares[$0] ?? 0) }
        return Parallel.map(n * n * n) { k in
            let tone = SIMD3(Float(k / (n * n)), Float(k / n % n), Float(k % n)) * step + Self.low + step / 2
            let own = chance(tone, color)
            // The table is very even; only shadows make it darker.
            let d = tone - table, shift = (d.x + d.y + d.z) / 3, r = simd_length_squared(d - shift)
            let ground = exp(-r / (2 * 0.06 * 0.06)) / (0.06 * 0.06) * (0.8 * exp(-shift * shift / (2 * 0.07 * 0.07)) / (0.07 * 2.5066) + (shift < 0 && shift > -1.8 ? 0.2 / 1.8 : 0)) + 0.002
            var all = 0.5 * ground
            for o in others { all += o.1 * chance(tone, o.0) }
            return log(own / all)
        }
    }
}
