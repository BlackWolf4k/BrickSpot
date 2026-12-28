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
    private let spread: Spread

    /// `colors` are the colours that may lie on the table, with their number of pieces.
    public init(colors: [Int: Int], palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)], light: Light) {
        // Seen with an iPhone 14, in sRGB relative to the table.
        let seen: [Int: SIMD3<Float>] = light == .flash
            ? [0: SIMD3(0.01, 0.02, 0.02), 72: SIMD3(0.28, 0.30, 0.31), 71: SIMD3(0.64, 0.65, 0.66), 28: SIMD3(0.53, 0.46, 0.32), 84: SIMD3(0.66, 0.42, 0.22), 19: SIMD3(1.00, 0.89, 0.64), 25: SIMD3(1.02, 0.58, 0.18),
               182: SIMD3(0.80, 0.41, 0.08), 484: SIMD3(0.51, 0.24, 0.04), 1136: SIMD3(0.85, 0.30, 0.09)]
            : [0: SIMD3(0.08, 0.08, 0.08), 72: SIMD3(0.51, 0.52, 0.54), 71: SIMD3(0.90, 0.91, 0.92), 28: SIMD3(0.79, 0.68, 0.47), 84: SIMD3(0.90, 0.59, 0.29), 19: SIMD3(1.03, 0.94, 0.66), 25: SIMD3(1.16, 0.63, 0.01),
               182: SIMD3(0.92, 0.44, 0.02), 484: SIMD3(0.82, 0.40, 0.01), 1136: SIMD3(0.98, 0.29, 0.02)]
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
            if known?.isClear == true { clear.insert(c); if seen[c] == nil { v /= max(0.5, v.max()) } }
            looks[c] = SIMD3(TableScene.tone(v.x), TableScene.tone(v.y), TableScene.tone(v.z))
        }
        spread = light == .flash ? .flash : .room
        let total = Float(max(1, colors.values.reduce(0, +)))
        self.looks = looks; isClear = clear; isGuessed = guessed
        shares = colors.mapValues { 0.5 * (0.5 * Float($0) / total + 0.5 / Float(colors.count)) }
    }

    /// How much the pixels of one colour differ, in doublings of brightness, as measured on pieces whose colour is known.
    private struct Spread {
        /// Of the tint: everywhere, and more the darker a channel is, above all in strong colours. Clear plastic takes on some colour of what
        /// lies below it.
        var tint: Float, noise: Float, strongNoise: Float, clearTint: Float = 0.165, clearNoise: Float
        /// Of the brightness on a surface facing up, and the shares of pixels that lie in shade or mirror the light, with how far that goes.
        var level: Float, shade: Float, deepest: Float, gloss: Float, brightest: Float
        /// Mirrored light is white, so that the tint fades.
        var fading: Float
        static let flash = Spread(tint: 0.04, noise: 0.004, strongNoise: 0.075, clearNoise: 0.03, level: 0.18, shade: 0.11, deepest: 1.65, gloss: 0.07, brightest: 2.8, fading: 0.25)
        static let room = Spread(tint: 0.043, noise: 0.007, strongNoise: 0.094, clearNoise: 0.02, level: 0.12, shade: 0.39, deepest: 3, gloss: 0.12, brightest: 0.72, fading: 0)
    }

    /// Chance of seeing `tone` on plastic of a colour: a little lighter or darker, in shade, or with a reflection.
    private func chance(_ tone: SIMD3<Float>, _ color: Int) -> Float {
        guard let look = looks[color] else { return 0.002 }
        let clear = isClear.contains(color), guess: Float = isGuessed.contains(color) ? 0.3 : 0
        let d = tone - look, shift = (d.x + d.y + d.z) / 3, r = d - shift
        let strong = clear ? 0 : spread.strongNoise * (exp2(look.max()) - exp2(look.min()))
        func width(_ v: Float) -> Float { let n = (clear ? spread.clearNoise : spread.noise) / exp2(v), s = strong / exp2(v), t = clear ? spread.clearTint : spread.tint; return sqrt(t * t + n * n + s * s + guess * guess) }
        let w = SIMD3(width(look.x), width(look.y), width(look.z)), fade = 1 + spread.fading * max(0, shift), off = simd_length_squared(r / w) / (fade * fade)
        // Pixels far off are rare, but not as rare as a bell curve would have it.
        let tint = 1 / ((1 + off / 2) * (1 + off / 2) * pow(w.x * w.y * w.z, 2 / 3) * fade * fade)
        let even = sqrt(spread.level * spread.level + guess * guess), deepest = spread.deepest * (clear ? 0.6 : 1)
        var level = (1 - spread.shade - spread.gloss) * exp(-shift * shift / (2 * even * even)) / (even * 2.5066)
        if shift < 0, shift > -deepest { level += spread.shade * 2 / deepest * (1 + shift / deepest) }
        if shift > 0, shift < spread.brightest { level += spread.gloss * 2 / spread.brightest * (1 - shift / spread.brightest) }
        return tint * level + 0.002
    }

    static let bins = 32, low = TableScene.tone(0), high = TableScene.tone(1.3)

    @inline(__always) static func bin(_ v: Float) -> Int { let k = Int((TableScene.tone(v) - low) * (Float(bins) / (high - low))); return max(0, min(bins - 1, k)) }
    @inline(__always) static func index(_ c: SIMD3<Float>) -> Int { (bin(c.x) * bins + bin(c.y)) * bins + bin(c.z) }

    /// For every kind of pixel, how much it speaks for the colour rather than for anything else: positive for, negative against. Without a
    /// colour, for the plain table.
    public func evidence(for color: Int?) -> [Float] {
        guard color.map({ looks[$0] != nil }) ?? true else { return [Float](repeating: 0, count: Self.bins * Self.bins * Self.bins) }
        let table = SIMD3<Float>(repeating: TableScene.tone(1)), step = (Self.high - Self.low) / Float(Self.bins), n = Self.bins
        let others = looks.keys.map { ($0, shares[$0] ?? 0) }
        return Parallel.map(n * n * n) { k in
            let tone = SIMD3(Float(k / (n * n)), Float(k / n % n), Float(k % n)) * step + Self.low + step / 2
            // The table is very even; only shadows make it darker.
            let d = tone - table, shift = (d.x + d.y + d.z) / 3, r = simd_length_squared(d - shift)
            let ground = exp(-r / (2 * 0.06 * 0.06)) / (0.06 * 0.06) * (0.8 * exp(-shift * shift / (2 * 0.07 * 0.07)) / (0.07 * 2.5066) + (shift < 0 && shift > -1.8 ? 0.2 / 1.8 : 0)) + 0.002
            var all = 0.5 * ground
            for o in others { all += o.1 * chance(tone, o.0) }
            return log((color.map { chance(tone, $0) } ?? ground) / all)
        }
    }
}
