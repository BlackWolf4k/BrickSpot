import Foundation

/// A drawing reduced to what the piece finder needs: where the ink is, which colour every flat pixel has, and what is new.
struct InkMap: Sendable {
    let width: Int
    let height: Int
    /// True on outline ink, stud sides, arrows and the red outline around new pieces.
    let ink: [Bool]
    let colors: [RGB]
    /// True on the paper around the model.
    let isPaper: [Bool]
    /// True on red outlines and green arrows, which are printed over the model.
    let overlay: [Bool]
    /// True on the red outline only.
    let stroke: [Bool]
    /// The drawing marks its new pieces with a red outline.
    let hasOutline: Bool
    /// How many red lines lie between the picture's edge and each pixel: one means enclosed, two means seen through a gap. Empty without an outline.
    let level: [UInt8]

    /// Near-black areas are stud sides and gaps; black plastic is drawn as a lighter charcoal.
    static let inkLuma = 30

    init(_ bitmap: Bitmap, faces: FaceMap, overlays: Bool = true) {
        let w = bitmap.width, h = bitmap.height, n = w * h
        width = w
        height = h
        colors = bitmap.pixels
        isPaper = faces.labels.map { $0 == FaceMap.background }
        let dark = faces.faces.map { $0.color.luma < Self.inkLuma }
        var ink = faces.labels.map { $0 == FaceMap.ink || ($0 > 0 && dark[Int($0) - 1]) }
        guard overlays else {
            self.ink = ink
            overlay = [Bool](repeating: false, count: n)
            stroke = overlay
            hasOutline = false
            level = []
            return
        }

        // The outline is a thin line in a red with a touch of blue; red plastic has none and forms thicker areas.
        var red = [Bool](repeating: false, count: n)
        var tint = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let p = bitmap.pixels[i]
            red[i] = p.r > 135 && p.g < 78 && p.b < 78 && Int(p.r) - Int(max(p.g, p.b)) > 80
            tint[i] = Int16(p.b) - Int16(p.g)
        }
        let solidRed = Self.opened(red, w, h, radius: 2)
        var stroke = [Bool](repeating: false, count: n)
        for y in 0..<h { for x in 0..<w where red[y * w + x] && !solidRed[y * w + x] {
            var total = 0, count = 0
            for yy in max(0, y - 3)...min(h - 1, y + 3) { for xx in max(0, x - 3)...min(w - 1, x + 3) where red[yy * w + xx] && !solidRed[yy * w + xx] { total += Int(tint[yy * w + xx]); count += 1 } }
            stroke[y * w + x] = total >= count * 6
        } }
        // Where it crosses dark lines or dark plastic it is paler, but it goes on.
        let pale = bitmap.pixels.map { p -> Bool in
            let r = Int(p.r), o = Int(max(p.g, p.b))
            return Int(p.b) >= Int(p.g) - 8 && (r > 80 && r - o > 24 || r - o > 18 && 2 * r > 3 * o)
        }
        let solidPale = Self.opened(zip(pale, stroke).map { $0 || $1 }, w, h, radius: 3)
        Self.grow(&stroke, w, h) { pale[$0] && !solidPale[$0] }
        let strokes = stroke.lazy.filter { $0 }.count
        var overlay = stroke
        for i in 0..<n {
            let p = bitmap.pixels[i]
            let arrow = Int(p.g) - Int(p.r) > 50 && Int(p.g) - Int(p.b) > 30
            if stroke[i] || arrow { ink[i] = true; overlay[i] = true }
        }
        self.overlay = overlay
        self.stroke = stroke
        self.ink = ink

        hasOutline = strokes > 40
        // Count outline crossings from the edge of the picture inwards: once is new, twice is an old piece seen through a gap.
        level = hasOutline ? Self.crossings(stroke, arrow: zip(overlay, stroke).map { $0 && !$1 }, w, h) : []
    }

    /// How much of every face lies inside a closed red outline.
    func enclosed(_ faces: FaceMap) -> [Float] {
        guard hasOutline else { return [] }
        var inside = [Int32](repeating: 0, count: faces.faces.count)
        for (i, f) in faces.labels.enumerated() where f > 0 && level[i] % 2 == 1 { inside[Int(f) - 1] += 1 }
        return zip(inside, faces.faces).map { Float($0) / Float(max(1, $1.area)) }
    }

    /// Adds every pixel that `isNext` allows and that touches what is there already, `rounds` times over.
    private static func grow(_ m: inout [Bool], _ w: Int, _ h: Int, rounds: Int = .max, _ isNext: (Int) -> Bool) {
        var ring = m.indices.filter { m[$0] }, round = 0
        while !ring.isEmpty, round < rounds {
            var next: [Int] = []
            for i in ring {
                let x = i % w, y = i / w
                for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) { let j = yy * w + xx; if !m[j], isNext(j) { m[j] = true; next.append(j) } } }
            }
            ring = next
            round += 1
        }
    }

    /// Smallest number of outline strokes between the picture's edge and each pixel.
    private static func crossings(_ stroke: [Bool], arrow: [Bool], _ w: Int, _ h: Int) -> [UInt8] {
        // Arrows are printed over the line, which goes on underneath.
        var wall = stroke
        grow(&wall, w, h, rounds: 8) { arrow[$0] }
        // Close one-pixel gaps so the fill cannot leak through a broken line.
        let stroke = wall
        for y in 1..<max(1, h - 1) { for x in 1..<max(1, w - 1) where !stroke[y * w + x] {
            let i = y * w + x
            if (stroke[i - 1] && stroke[i + 1]) || (stroke[i - w] && stroke[i + w]) || (stroke[i - w - 1] && stroke[i + w + 1]) || (stroke[i - w + 1] && stroke[i + w - 1]) { wall[i] = true }
        } }
        var level = [UInt8](repeating: .max, count: w * h)
        var current: [Int32] = [], next: [Int32] = []
        for x in 0..<w { for y in [0, h - 1] { let i = y * w + x; if level[i] == .max { level[i] = wall[i] ? 1 : 0; if wall[i] { next.append(Int32(i)) } else { current.append(Int32(i)) } } } }
        for y in 0..<h { for x in [0, w - 1] { let i = y * w + x; if level[i] == .max { level[i] = wall[i] ? 1 : 0; if wall[i] { next.append(Int32(i)) } else { current.append(Int32(i)) } } } }
        var depth: UInt8 = 0
        while !current.isEmpty || !next.isEmpty {
            if current.isEmpty { current = next; next = []; depth += 1 }
            while let c = current.popLast() {
                let i = Int(c), x = i % w, y = i / w
                func step(_ j: Int) {
                    guard level[j] == .max else { return }
                    if wall[j] && !wall[i] { level[j] = depth + 1; next.append(Int32(j)) } else { level[j] = depth; current.append(Int32(j)) }
                }
                if x > 0 { step(i - 1) }
                if x < w - 1 { step(i + 1) }
                if y > 0 { step(i - w) }
                if y < h - 1 { step(i + w) }
            }
            if depth > 200 { break }
        }
        return level
    }

    private static func opened(_ m: [Bool], _ w: Int, _ h: Int, radius: Int) -> [Bool] {
        func pass(_ v: [Bool], keep: Bool) -> [Bool] {
            // keep = true erodes, false dilates; separable box.
            var a = v, b = v
            for y in 0..<h { for x in 0..<w {
                var all = true, any = false
                for d in -radius...radius { let xx = x + d; let s = xx >= 0 && xx < w && v[y * w + xx]; all = all && s; any = any || s }
                a[y * w + x] = keep ? all : any
            } }
            for y in 0..<h { for x in 0..<w {
                var all = true, any = false
                for d in -radius...radius { let yy = y + d; let s = yy >= 0 && yy < h && a[yy * w + x]; all = all && s; any = any || s }
                b[y * w + x] = keep ? all : any
            } }
            return b
        }
        guard m.contains(true) else { return m }
        return pass(pass(m, keep: true), keep: false)
    }
}
