import CoreGraphics
import Foundation

/// Finds which catalogue entry a parts-box picture shows.
///
/// Both pictures come from the same render of the part, only at different sizes. Shape is compared by correlation, which does not
/// care about line thickness, and colour is compared separately.
struct PartMatcher: Sendable {
    struct Match: Sendable {
        let entry: Int
        /// 0 is identical.
        let cost: Double
        let runnerUp: Double
        /// Clear winner, not just the least bad option.
        var isCertain: Bool { cost < 0.35 && runnerUp - cost > 0.02 }
    }

    /// Size of the quick first comparison.
    private static let thumb = 20
    /// How many entries get the careful comparison.
    private static let shortlist = 10

    /// Blurred brightness of a part on a neutral background.
    private struct Plate: Sendable {
        let width: Int
        let height: Int
        let values: [Float]
        let colors: [RGB]
        let covered: [Bool]

        init(_ bitmap: Bitmap, _ mask: [Bool], width: Int, height: Int, blur: Bool) {
            var flat = bitmap
            // The two pictures may sit on different backgrounds; paint both mid-grey.
            for i in mask.indices where !mask[i] { flat.pixels[i] = RGB(255, 255, 255) }
            let small = flat.resized(width: width, height: height)
            var v = small.pixels.map { Float($0.luma) }
            if blur { v = Self.blurred(v, width, height) }
            self.width = width
            self.height = height
            values = v
            colors = small.pixels
            let sx = Double(bitmap.width) / Double(width), sy = Double(bitmap.height) / Double(height)
            covered = (0..<(width * height)).map { i in
                mask[min(bitmap.height - 1, Int((Double(i / width) + 0.5) * sy)) * bitmap.width + min(bitmap.width - 1, Int((Double(i % width) + 0.5) * sx))]
            }
        }

        private static func blurred(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {
            var a = v, b = v
            for y in 0..<h { for x in 0..<w {
                let l = v[y * w + max(0, x - 1)], r = v[y * w + min(w - 1, x + 1)]
                a[y * w + x] = (l + 2 * v[y * w + x] + r) / 4
            } }
            for y in 0..<h { for x in 0..<w {
                let u = a[max(0, y - 1) * w + x], d = a[min(h - 1, y + 1) * w + x]
                b[y * w + x] = (u + 2 * a[y * w + x] + d) / 4
            } }
            return b
        }
    }

    private struct Entry: Sendable {
        let width: Int
        let height: Int
        let thumb: Plate
        let plate: Plate
    }

    private let entries: [Entry]
    /// Parts-box size divided by inventory size; nil until it has been measured.
    var scale: Double?

    init(entries: [PartPicture]) {
        self.entries = entries.map { p in
            Entry(width: p.bounds.width, height: p.bounds.height,
                  thumb: Plate(p.bitmap, p.mask, width: Self.thumb, height: Self.thumb, blur: false),
                  plate: Plate(p.bitmap, p.mask, width: p.bounds.width, height: p.bounds.height, blur: true))
        }
    }

    func match(_ picture: PartPicture) -> Match? {
        let thumb = Plate(picture.bitmap, picture.mask, width: Self.thumb, height: Self.thumb, blur: false)
        let ranked = entries.indices.compactMap { i -> (index: Int, size: Double, cost: Double)? in
            guard let size = sizePenalty(picture, entries[i]) else { return nil }
            return (i, size, size + 1 - Self.correlation(thumb, entries[i].thumb, dx: 0, dy: 0) + Self.colorPenalty(thumb, entries[i].thumb, dx: 0, dy: 0))
        }.sorted { $0.cost < $1.cost }.prefix(Self.shortlist)

        var best: (Int, Double)?
        var second = 2.0
        for candidate in ranked where candidate.cost < ranked.first!.cost + 0.5 {
            let entry = entries[candidate.index]
            // Use the exact scale when it is known; stretching to equal boxes would smear one pixel of rounding across the part.
            let w = scale.map { Int((Double(picture.bounds.width) / $0).rounded()) } ?? entry.width
            let h = scale.map { Int((Double(picture.bounds.height) / $0).rounded()) } ?? entry.height
            guard w > 3, h > 3 else { continue }
            let plate = Plate(picture.bitmap, picture.mask, width: w, height: h, blur: true)
            var top = (value: -1.0, dx: 0, dy: 0)
            // Coarse grid first, then the neighbours of its best position.
            for step in [2, 1] {
                let center = top
                for iy in -1...1 { for ix in -1...1 {
                    let dx = center.dx + ix * step, dy = center.dy + iy * step
                    let c = Self.correlation(plate, entry.plate, dx: dx, dy: dy)
                    if c > top.value { top = (c, dx, dy) }
                } }
            }
            let cost = candidate.size + (1 - top.value) * 1.5 + Self.colorPenalty(plate, entry.plate, dx: top.dx, dy: top.dy)
            if cost < best?.1 ?? 2 { second = best?.1 ?? 2; best = (candidate.index, cost) } else { second = min(second, cost) }
        }
        return best.map { Match(entry: $0.0, cost: $0.1, runnerUp: second) }
    }

    /// Cost for having the wrong proportions or size; nil when it cannot be the same part.
    private func sizePenalty(_ picture: PartPicture, _ entry: Entry) -> Double? {
        let rw = Double(picture.bounds.width) / Double(entry.width), rh = Double(picture.bounds.height) / Double(entry.height)
        // One pixel of rounding matters a lot for tiny parts and not at all for long ones.
        let slackW = 2.5 / Double(entry.width), slackH = 2.5 / Double(entry.height)
        let stretch = max(0, abs(log(rw / rh)) - slackW - slackH)
        guard stretch < 0.25 else { return nil }
        var cost = stretch * 1.5
        if let scale { cost += (max(0, abs(log(rw / scale)) - slackW) + max(0, abs(log(rh / scale)) - slackH)) * 1.5 }
        return cost < 0.8 ? cost : nil
    }

    /// Median colour difference of overlapping pixels. Outline ink is a minority of the pixels, so it cannot sway a median.
    private static func colorPenalty(_ a: Plate, _ b: Plate, dx: Int, dy: Int) -> Double {
        let ox = (b.width - a.width) / 2 + dx, oy = (b.height - a.height) / 2 + dy
        var histogram = [Int](repeating: 0, count: 766)
        var count = 0
        for y in max(0, oy)..<max(max(0, oy), min(b.height, a.height + oy)) {
            for x in max(0, ox)..<max(max(0, ox), min(b.width, a.width + ox)) {
                let i = (y - oy) * a.width + x - ox, j = y * b.width + x
                guard a.covered[i], b.covered[j] else { continue }
                histogram[a.colors[i].distance(to: b.colors[j])] += 1
                count += 1
            }
        }
        guard count > 0 else { return 0.6 }
        var seen = 0, median = 0
        while seen * 2 < count { seen += histogram[median]; median += 1 }
        return min(0.6, Double(max(0, median - 14)) / 120)
    }

    /// Normalised correlation of two brightness plates, centred on each other and shifted by (dx, dy).
    private static func correlation(_ a: Plate, _ b: Plate, dx: Int, dy: Int) -> Double {
        let ox = (b.width - a.width) / 2 + dx, oy = (b.height - a.height) / 2 + dy
        let x0 = min(0, ox), y0 = min(0, oy), x1 = max(b.width, a.width + ox), y1 = max(b.height, a.height + oy)
        var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0
        a.values.withUnsafeBufferPointer { pa in b.values.withUnsafeBufferPointer { pb in
            for y in y0..<y1 { for x in x0..<x1 {
                let ax = x - ox, ay = y - oy
                let va = (ax >= 0 && ay >= 0 && ax < a.width && ay < a.height ? pa[ay * a.width + ax] : 255) / 255
                let vb = (x >= 0 && y >= 0 && x < b.width && y < b.height ? pb[y * b.width + x] : 255) / 255
                sa += va; sb += vb; saa += va * va; sbb += vb * vb; sab += va * vb
            } }
        } }
        let n = Float((x1 - x0) * (y1 - y0))
        let cov = sab / n - sa / n * sb / n, va = saa / n - sa / n * sa / n, vb = sbb / n - sb / n * sb / n
        guard va > 1e-6, vb > 1e-6 else { return 0 }
        return Double(cov / (va * vb).squareRoot())
    }
}
