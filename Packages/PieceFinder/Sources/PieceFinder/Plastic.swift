import Foundation
import simd

/// How plastic of each colour looks next to the white table, and how surely a pixel belongs to it.
public struct Plastic: Sendable {
    public enum Light: Sendable { case room, flash }

    let light: Light
    /// Red, green and blue next to the table, on a surface facing up, in the light the colours were measured in.
    let looks: [Int: SIMD3<Float>]
    let isClear: Set<Int>
    /// Not seen on a table yet, only known from the palette.
    let isGuessed: Set<Int>
    /// How often each colour is to be expected; 0.5 is left for the table.
    let shares: [Int: Float]
    private let spread: Spread

    /// `colors` are the colours that may lie on the table, with their number of pieces.
    public init(colors: [Int: Int], palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)], light: Light) {
        self.light = light
        // Seen with an iPhone 14, in sRGB relative to the table. Clear orange is stronger than sRGB can show, and the camera cuts its blue off at
        // zero; so much more stray light it takes until there is any.
        let seen: [Int: SIMD3<Float>] = light == .flash
            ? [0: SIMD3(0.01, 0.02, 0.02), 72: SIMD3(0.28, 0.30, 0.31), 71: SIMD3(0.64, 0.65, 0.66), 28: SIMD3(0.53, 0.46, 0.32), 84: SIMD3(0.66, 0.42, 0.22), 19: SIMD3(1.00, 0.89, 0.64), 25: SIMD3(1.02, 0.58, 0.18),
               182: SIMD3(0.80, 0.41, 0.08), 484: SIMD3(0.51, 0.24, 0.04), 1136: SIMD3(0.85, 0.30, 0.09)]
            : [0: SIMD3(0.08, 0.08, 0.08), 72: SIMD3(0.51, 0.52, 0.54), 71: SIMD3(0.90, 0.91, 0.92), 28: SIMD3(0.79, 0.68, 0.47), 84: SIMD3(0.90, 0.59, 0.29), 19: SIMD3(1.03, 0.94, 0.66), 25: SIMD3(1.16, 0.63, 0.01),
               182: SIMD3(0.92, 0.44, -0.11), 484: SIMD3(0.82, 0.40, 0.01), 1136: SIMD3(0.98, 0.29, 0.02)]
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
            looks[c] = v
        }
        spread = light == .flash ? .flash : .room
        let total = Float(max(1, colors.values.reduce(0, +)))
        self.looks = looks; isClear = clear; isGuessed = guessed
        shares = colors.mapValues { 0.5 * (0.5 * Float($0) / total + 0.5 / Float(colors.count)) }
    }

    /// How much the pixels of one colour differ, in doublings of brightness, as measured on pieces whose colour is known.
    fileprivate struct Spread {
        /// Of the tint: everywhere, and more the darker a channel is, above all in strong colours. Clear plastic takes on some colour of what
        /// lies below it.
        var tint: Float, noise: Float, strongNoise: Float, clearTint: Float = 0.165, clearNoise: Float
        /// Of the brightness on a surface facing up, and the shares of pixels that lie in shade or mirror the light, with how far that goes.
        var level: Float, shade: Float, deepest: Float, gloss: Float, brightest: Float
        /// Shiny plastic mirrors a little of whatever is around it, of all colours the same amount, as a share of the light from the table. That
        /// changes nothing about light plastic, but black may look half or twice as dark for it.
        var mirrored: Float
        /// Mirrored light is white, so that the tint fades.
        var fading: Float
        static let flash = Spread(tint: 0.04, noise: 0.004, strongNoise: 0.075, clearNoise: 0.03, level: 0.18, shade: 0.11, deepest: 1.65, gloss: 0.07, brightest: 2.8, mirrored: 0.0002, fading: 0.25)
        static let room = Spread(tint: 0.043, noise: 0.007, strongNoise: 0.094, clearNoise: 0.02, level: 0.12, shade: 0.39, deepest: 3, gloss: 0.12, brightest: 0.72, mirrored: 0.0045, fading: 0)
    }

    /// One colour, made ready to be compared with many pixels.
    struct Swatch: Sendable {
        /// Doublings of brightness for red, green and blue.
        let look: SIMD3<Float>
        private let widths: SIMD3<Float>, tint: Float, level: Float, even: Float, shade: Float, deepest: Float, gloss: Float, brightest: Float, fading: Float

        fileprivate init(_ v: SIMD3<Float>, isClear: Bool, isGuessed: Bool, _ s: Spread) {
            look = SIMD3(TableScene.tone(v.x), TableScene.tone(v.y), TableScene.tone(v.z))
            let strong = isClear ? 0 : s.strongNoise * (exp2(look.max()) - exp2(look.min())), guess: Float = isGuessed ? 0.3 : 0
            func width(_ v: Float) -> Float { let n = (isClear ? s.clearNoise : s.noise) / exp2(v), d = strong / exp2(v), t = isClear ? s.clearTint : s.tint; return sqrt(t * t + n * n + d * d + guess * guess) }
            let w = SIMD3(width(look.x), width(look.y), width(look.z))
            widths = 1 / w
            tint = 1 / pow(w.x * w.y * w.z, 2 / 3)
            let most = max(0, v.max()), sway = TableScene.tone(pow(pow(most, 2.2) + s.mirrored, 1 / 2.2)) - TableScene.tone(most)
            level = sqrt(s.level * s.level + guess * guess + sway * sway)
            even = (1 - s.shade - s.gloss) / (level * 2.5066)
            // What lies below clear plastic can make it almost black.
            deepest = s.deepest * (isClear ? 1.3 : 1)
            shade = s.shade * 2 / deepest; gloss = s.gloss * 2 / s.brightest; brightest = s.brightest; fading = s.fading
        }

        /// Chance of seeing `tone` on plastic of this colour: a little lighter or darker, in shade, or with a reflection.
        @inline(__always) func chance(_ tone: SIMD3<Float>) -> Float {
            let d = tone - look, shift = (d.x + d.y + d.z) / 3, fade = 1 + fading * max(0, shift), faint = 1 / (fade * fade), off = simd_length_squared((d - shift) * widths) * faint
            // Pixels far off are rare, but not as rare as a bell curve would have it.
            let rare = 1 / (1 + off / 2)
            var v = abs(shift) < 6 * level ? even * exp(-shift * shift / (2 * level * level)) : 0
            if shift < 0, shift > -deepest { v += shade * (1 + shift / deepest) }
            if shift > 0, shift < brightest { v += gloss * (1 - shift / brightest) }
            return rare * rare * tint * faint * v + 0.002
        }
    }

    /// All colours as they look in some light.
    func swatches(in light: TableLight) -> [(color: Int, swatch: Swatch)] {
        looks.keys.sorted().map { c in (c, Swatch(light.look(looks[c]!), isClear: isClear.contains(c), isGuessed: isGuessed.contains(c), spread)) }
    }

    static let bins = 32, low = TableScene.tone(0), high = TableScene.tone(1.3)

    @inline(__always) static func bin(_ v: Float) -> Int { let k = Int((TableScene.tone(v) - low) * (Float(bins) / (high - low))); return max(0, min(bins - 1, k)) }
    @inline(__always) static func index(_ c: SIMD3<Float>) -> Int { (bin(c.x) * bins + bin(c.y)) * bins + bin(c.z) }
    /// Doublings of brightness in the middle of a kind of pixel.
    @inline(__always) static func tone(ofKind k: Int) -> SIMD3<Float> { SIMD3(Float(k / (bins * bins)), Float(k / bins % bins), Float(k % bins)) * ((high - low) / Float(bins)) + low + (high - low) / Float(bins) / 2 }

    /// Chance of seeing `tone` on the plain table. It is very even; only shadows make it darker.
    static func ground(_ tone: SIMD3<Float>) -> Float {
        let d = tone - TableScene.tone(1), shift = (d.x + d.y + d.z) / 3, r = simd_length_squared(d - shift)
        return exp(-r / (2 * 0.06 * 0.06)) / (0.06 * 0.06) * (0.8 * exp(-shift * shift / (2 * 0.07 * 0.07)) / (0.07 * 2.5066) + (shift < 0 && shift > -1.8 ? 0.2 / 1.8 : 0)) + 0.002
    }

    /// For every colour and every kind of pixel, how much it speaks for that colour rather than for anything else: positive for, negative
    /// against. The plain table comes without a colour.
    func evidence(in light: TableLight) -> [Int?: [Float]] {
        let n = Self.bins * Self.bins * Self.bins, swatches = swatches(in: light), weights = swatches.map { shares[$0.color] ?? 0 }
        let chances = Parallel.map(swatches.count) { c in let s = swatches[c].swatch; return (0..<n).map { s.chance(Self.tone(ofKind: $0)) } }
        let ground = (0..<n).map { Self.ground(Self.tone(ofKind: $0)) }
        var all = ground.map { 0.5 * $0 }
        for (c, w) in zip(chances, weights) { for k in 0..<n { all[k] += w * c[k] } }
        let sum = all, logs = Parallel.map(swatches.count + 1) { c in let own = c < chances.count ? chances[c] : ground; return (0..<n).map { log(own[$0] / sum[$0]) } }
        return Dictionary(uniqueKeysWithValues: logs.enumerated().map { ($0 < swatches.count ? swatches[$0].color : nil, $1) })
    }
}
