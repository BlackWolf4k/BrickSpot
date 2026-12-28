import CoreVideo
import Foundation
import simd

/// How the light falls on the table and what the camera makes of it, compared with the light that the colours of the plastic were measured in.
public struct TableLight: Sendable, Hashable {
    /// By how many doublings of brightness plastic is lighter next to the table.
    public var level: Float = 0
    /// How many times as much light and dark plastic differ.
    public var contrast: Float = 1
    /// How much light from all around even black plastic mirrors, as a share of the table's brightness.
    public var haze: Float = 0
    /// How much more of that light is red or blue rather than green, and how much more of these colours the plastic itself shows, in doublings.
    /// A window next to a lamp does that.
    public var hazeTint = SIMD2<Float>.zero, tint = SIMD2<Float>.zero

    public init() {}

    /// Enough to make some colours look like others.
    public func isNotably(differentFrom o: TableLight, by k: Float = 1) -> Bool {
        abs(level - o.level) > 0.05 * k || abs(contrast - o.contrast) > 0.05 * k || abs(haze - o.haze) > 0.0125 * k
            || simd_reduce_max(abs(hazeTint - o.hazeTint)) > 0.0125 * k || simd_reduce_max(abs(tint - o.tint)) > 0.04 * k
    }

    /// What a colour looks like in it; both are relative to the table.
    func look(_ v: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ v: Float, _ haze: Float, _ level: Float) -> Float { max(0, haze + (1 - haze) * exp2(level) * (v < 0 ? v : pow(v, contrast))) }
        return SIMD3(one(v.x, haze + hazeTint.x, level + tint.x), one(v.y, haze, level), one(v.z, haze + hazeTint.y, level + tint.y))
    }
}

/// The evenly coloured areas of a picture that sharp edges enclose. Those are faces of bricks: shadows on the table have soft borders.
public struct ColorAreas: Sendable {
    struct Area: Sendable { let tone: SIMD3<Float>; var size: Float }
    private(set) var areas: [Area] = []
    /// In so many pictures of the same table they were seen.
    private(set) var pictures = 1

    /// Works on a picture of half the size, which is enough and much quicker.
    public init(_ photo: Photo) { self.init(TableScene(photo.halved(), cell: 12)) }

    init(_ s: TableScene) {
        let w = s.width, h = s.height, edges = EdgeMap(s).strength
        let isEven = (0..<(w * h)).map { i -> Bool in
            let c = s.color(i)
            // The table itself is of no interest.
            return edges[i] < Self.soft && !(c.min() > 0.88 && c.max() - c.min() < 0.07)
        }
        var isDone = [Bool](repeating: false, count: w * h), area: [Int] = []
        for seed in 0..<(w * h) where isEven[seed] && !isDone[seed] {
            area.removeAll(keepingCapacity: true)
            area.append(seed)
            isDone[seed] = true
            var head = 0, sum = SIMD3<Float>.zero, border = 0, sharp = 0
            while head < area.count {
                let i = area[head], x = i % w, y = i / w, c = s.color(i)
                head += 1
                sum += SIMD3(TableScene.tone(c.x), TableScene.tone(c.y), TableScene.tone(c.z))
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let a = x + dx, b = y + dy
                    guard a >= 0, b >= 0, a < w, b < h else { border += 1; continue }
                    let j = b * w + a
                    if isEven[j] { if !isDone[j] { isDone[j] = true; area.append(j) }; continue }
                    // How sharp the border is shows a little further out.
                    border += 1
                    for k in 0..<4 {
                        let p = x + dx * (k + 1), q = y + dy * (k + 1)
                        if p >= 0, q >= 0, p < w, q < h, edges[q * w + p] > Self.sharp { sharp += 1; break }
                    }
                }
            }
            if area.count >= Self.smallest, Float(sharp) > Self.closed * Float(border) { areas.append(Area(tone: sum / Float(area.count), size: Float(area.count))) }
        }
    }

    /// Changes per pixel, in doublings of brightness: of an even surface at most, and of a sharp edge at least. And how much of its border has to
    /// be sharp, and the number of pixels it needs.
    private static let soft: Float = 0.05, sharp: Float = 0.14, closed: Float = 0.75, smallest = 40

    fileprivate init(joining parts: [ColorAreas], from pictures: Int) {
        areas = parts.flatMap(\.areas)
        self.pictures = pictures
    }
}

/// Follows how the light falls on the table while the live picture goes on. One quarter of it at a time is enough, which takes little work.
public struct LightMeter: Sendable {
    public fileprivate(set) var light = TableLight()
    /// What the quarters of the picture showed lately, the newest last. In dim light, the noise of the camera makes areas come and go, and a
    /// single picture may say something else than the one before.
    fileprivate var looks = [[ColorAreas]](repeating: [], count: 4)
    /// The best explanation of the newest look at every quarter. When it changes, somebody may have switched on a lamp.
    fileprivate var guess = TableLight()
    /// How much speaks for another light than `light` so far.
    fileprivate var doubt: Float = 0
    fileprivate var next = 0, isMeasured = false

    /// So many looks at the whole picture count.
    fileprivate static let memory = 3

    public init() {}

    /// Drops everything that was seen so far, such as after a flash. The light counts as it was until a whole new picture clearly says something
    /// else.
    public mutating func startAnew() { looks = [[ColorAreas]](repeating: [], count: 4) }

    fileprivate var newest: ColorAreas { ColorAreas(joining: looks.compactMap(\.last), from: 1) }
    fileprivate var all: ColorAreas { ColorAreas(joining: looks.flatMap { $0 }, from: looks[0].count) }
}

extension Finder {
    /// How the light falls on the table in a picture.
    public func light(in photo: Photo, isFlash: Bool) -> TableLight { plastics[isFlash ? .flash : .room]!.light(for: ColorAreas(photo)) }

    /// Measures the light again with the next quarter of the live picture, or with all of it the first time and after a sudden change.
    public func follow(_ meter: LightMeter, _ frame: CVPixelBuffer) -> LightMeter {
        let plastic = plastics[.room]!
        var m = meter
        func look(at count: Int) -> Bool {
            for _ in 0..<count {
                guard let part = Photo(frame, quarter: m.next) else { return false }
                m.looks[m.next] = (m.looks[m.next] + [ColorAreas(TableScene(part, cell: 12))]).suffix(LightMeter.memory)
                m.next = (m.next + 1) % 4
            }
            return true
        }
        let isFirst = m.looks.contains(where: \.isEmpty)
        if isFirst { m.startAnew() }
        guard look(at: isFirst ? 4 : 1) else { return meter }
        if !isFirst { m.guess = plastic.light(for: m.newest, from: meter.guess, rounds: 8).light }
        if isFirst || m.guess.isNotably(differentFrom: meter.guess) {
            guard isFirst || look(at: 3) else { return meter }
            let now = m.newest
            m.guess = plastic.light(for: now, orFrom: m.light)
            if !m.isMeasured || plastic.gain(of: m.guess, over: m.light, for: now) > Plastic.sudden {
                m.light = m.guess
                m.looks = m.looks.map { $0.suffix(1) }
                m.doubt = 0
                m.isMeasured = true
                return m
            }
        }
        // Everything else happens slowly. Something always explains the pictures a little better, which only counts if it goes on and on.
        guard m.next == 0 else { return m }
        let all = m.all, best = plastic.light(for: all, orFrom: m.light)
        m.doubt = max(0, m.doubt + plastic.gain(of: best, over: m.light, for: all) - Plastic.chance)
        if m.doubt > Plastic.slow { m.light = best; m.doubt = 0 }
        return m
    }
}

extension Plastic {
    /// How much the light may differ from the one the colours were measured in before that gets unlikely.
    private static let usual: (level: Float, contrast: Float, haze: Float, hazeTint: Float, tint: Float) = (0.2, 0.2, 0.04, 0.02, 0.05)
    /// Steps that change the light: every number by itself, and together where one makes up for another.
    private static let ways: [@Sendable (inout TableLight, Float) -> Void] = [
        { $0.level += $1 }, { $0.contrast += $1 }, { $0.haze += $1 / 4 },
        { $0.level += $1; $0.contrast += $1 }, { $0.contrast += $1; $0.haze += $1 / 4 }, { $0.level += $1; $0.haze -= $1 / 4 },
        { $0.hazeTint.x += $1 / 4 }, { $0.hazeTint.y += $1 / 4 }, { $0.tint.x += $1 }, { $0.tint.y += $1 },
        { $0.hazeTint += $1 / 4 }, { $0.tint += $1 }, { $0.tint.x += $1; $0.hazeTint.x -= $1 / 4 }, { $0.tint.y += $1; $0.hazeTint.y -= $1 / 4 },
    ]
    /// Every area counts as `voicesEach` independent ones, but all together not as more than `voices`: a few bricks can be explained by many lights.
    private static let voicesEach: Float = 2, voices: Float = 60
    /// Lights to start from: the one the colours were measured in, and one in which light and dark differ more, as cameras make it when it gets
    /// darker. From one of them alone, the search may end with a poor explanation.
    private static let starts: [TableLight] = {
        var harsh = TableLight()
        harsh.level = -0.3; harsh.contrast = 1.5; harsh.haze = 0.04
        return [TableLight(), harsh]
    }()
    /// How much better a light has to explain the areas to take the place of another, as the logarithm of how many times more likely it makes
    /// them: at once, and all looks taken together. Of every one of these, the first part does not count, because seven numbers that fit best
    /// always gain that much by chance.
    static let sudden: Float = 20, slow: Float = 10, chance: Float = 3.5

    /// The light that explains best what the areas look like, wherever the search starts.
    func light(for areas: ColorAreas, orFrom more: TableLight? = nil) -> TableLight {
        (Self.starts + (more.map { [$0] } ?? [])).map { light(for: areas, from: $0, rounds: 24) }.max { $0.quality < $1.quality }!.light
    }

    func gain(of a: TableLight, over b: TableLight, for areas: ColorAreas) -> Float { light(for: areas, from: a, rounds: 0).quality - light(for: areas, from: b, rounds: 0).quality }

    /// The light that explains best what the areas look like, starting from what is known so far, and how well it does. Nobody has to say what
    /// they are: only a few colours can lie on the table, and all of them get lighter or darker together.
    func light(for found: ColorAreas, from start: TableLight, rounds: Int) -> (light: TableLight, quality: Float) {
        // Large ones count more, but not as much as their size.
        let sizes = found.areas.map { sqrt($0.size) }, all = sizes.reduce(0, +)
        guard found.areas.count >= 6 else { return (start, 0) }
        let voices = min(Self.voices, Self.voicesEach * Float(found.areas.count) / Float(found.pictures))
        let spots = zip(found.areas, sizes).map { (tone: $0.tone, weight: $1 / all, ground: Self.ground($0.tone)) }
        var shares = Dictionary(uniqueKeysWithValues: looks.keys.map { ($0, 2 * (self.shares[$0] ?? 0)) })
        /// How well a light explains them.
        func quality(_ l: TableLight) -> Float {
            let s = swatches(in: l).map { ($0.swatch, shares[$0.color] ?? 0) }
            let sum = spots.reduce(Float(0)) { sum, p in sum + p.weight * log(s.reduce(0.1 * p.ground) { $0 + $1.1 * $1.0.chance(p.tone) }) }
            let drift = SIMD3(l.level / Self.usual.level, (l.contrast - 1) / Self.usual.contrast, l.haze / Self.usual.haze)
            return voices * sum - (simd_length_squared(drift) + simd_length_squared(l.hazeTint / Self.usual.hazeTint) + simd_length_squared(l.tint / Self.usual.tint)) / 2
        }
        /// Which colours there seem to be.
        func recount(_ l: TableLight) {
            let s = swatches(in: l)
            var sums = [Float](repeating: 0, count: s.count)
            for p in spots {
                let v = s.map { (shares[$0.color] ?? 0) * $0.swatch.chance(p.tone) }, sum = v.reduce(0.1 * p.ground, +)
                for k in s.indices { sums[k] += p.weight * v[k] / sum }
            }
            let total = max(1e-6, sums.reduce(0, +))
            for (k, c) in s.enumerated() { shares[c.color] = 0.8 * sums[k] / total + 0.2 * 2 * (self.shares[c.color] ?? 0) }
        }
        var best = start, step: Float = 0.08
        for _ in 0..<(rounds == 0 ? 3 : 1) { recount(best) }
        var top = quality(best)
        for round in 0..<rounds {
            let before = best
            for way in Self.ways {
                for d in [step, -step] {
                    var l = best
                    way(&l, d)
                    guard l.contrast > 0.4, l.haze > -0.08, l.haze < 0.3 else { continue }
                    let q = quality(l)
                    if q > top { top = q; best = l; break }
                }
            }
            if best == before { step /= 2; if step < 0.004 { break } }
            if round % 4 == 3 { recount(best); top = quality(best) }
        }
        return (best, top)
    }
}
