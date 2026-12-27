import Foundation

/// One flat-coloured surface of a drawing, bounded by outline ink.
struct Face: Sendable {
    var area = 0
    var bounds = PixelRect(x: 0, y: 0, width: 0, height: 0)
    var color = RGB(0, 0, 0)
}

/// A drawing split into flat faces.
struct FaceMap: Sendable {
    static let background: Int32 = 0
    static let ink: Int32 = -1

    let width: Int
    let height: Int
    /// 0 is background, -1 is outline ink, anything else indexes `faces` (offset by one).
    var labels: [Int32]
    var faces: [Face]
}

enum FaceSegmenter {
    /// How far a pixel may drift from its face's average colour (sum over the three channels).
    private static let faceTolerance = 27
    /// Largest jump between neighbouring pixels of the same face.
    private static let stepTolerance = 18

    static func segment(_ bitmap: Bitmap, background: RGB) -> FaceMap {
        let w = bitmap.width, h = bitmap.height, n = w * h
        var labels = [Int32](repeating: FaceMap.ink, count: n)
        var faces: [Face] = []
        var queue = [Int32](repeating: 0, count: n)

        bitmap.pixels.withUnsafeBufferPointer { px in
            labels.withUnsafeMutableBufferPointer { lab in
                for i in 0..<n where px[i].distance(to: background) <= 12 { lab[i] = FaceMap.background }
                removeSpecks(lab, w, h, &queue)

                // Flattest pixels seed first, so faces grow from their middle and stop at the ink.
                for pass in 0..<2 {
                    let seedLimit = pass == 0 ? 8 : 16
                    for seed in 0..<n where lab[seed] == FaceMap.ink {
                        let sx = seed % w, sy = seed / w
                        guard sx > 0, sy > 0, sx < w - 1, sy < h - 1 else { continue }
                        let c = px[seed]
                        let flat = [seed - 1, seed + 1, seed - w, seed + w].allSatisfy { c.distance(to: px[$0]) <= seedLimit }
                        guard flat else { continue }

                        let id = Int32(faces.count + 1)
                        var head = 0, tail = 1
                        queue[0] = Int32(seed)
                        lab[seed] = id
                        var sr = Int(c.r), sg = Int(c.g), sb = Int(c.b), count = 1
                        var minX = sx, maxX = sx, minY = sy, maxY = sy
                        while head < tail {
                            let i = Int(queue[head]); head += 1
                            let x = i % w, y = i / w
                            if x < minX { minX = x }; if x > maxX { maxX = x }; if y < minY { minY = y }; if y > maxY { maxY = y }
                            let p = px[i]
                            @inline(__always) func grow(_ j: Int) {
                                guard lab[j] == FaceMap.ink else { return }
                                let q = px[j]
                                guard p.distance(to: q) <= stepTolerance else { return }
                                let drift = abs(Int(q.r) * count - sr) + abs(Int(q.g) * count - sg) + abs(Int(q.b) * count - sb)
                                guard drift <= faceTolerance * count else { return }
                                lab[j] = id
                                queue[tail] = Int32(j); tail += 1
                                sr += Int(q.r); sg += Int(q.g); sb += Int(q.b); count += 1
                            }
                            if x > 0 { grow(i - 1) }
                            if x < w - 1 { grow(i + 1) }
                            if y > 0 { grow(i - w) }
                            if y < h - 1 { grow(i + w) }
                        }
                        if count < 4 {
                            for k in 0..<tail { lab[Int(queue[k])] = -2 }
                            continue
                        }
                        faces.append(Face(area: count, bounds: PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
                                          color: RGB(UInt8(sr / count), UInt8(sg / count), UInt8(sb / count))))
                    }
                }
                for i in 0..<n where lab[i] == -2 { lab[i] = FaceMap.ink }
                // Pure white is only used for paper and pointer arrows; white plastic is drawn slightly grey.
                let paper = Set(faces.indices.filter { min(faces[$0].color.r, faces[$0].color.g, faces[$0].color.b) >= 251 }.map { Int32($0 + 1) })
                if !paper.isEmpty { for i in 0..<n where paper.contains(lab[i]) { lab[i] = FaceMap.background } }
            }
        }
        return joined(FaceMap(width: w, height: h, labels: labels, faces: faces), bitmap)
    }

    /// White lines on dark plastic fade through the colour of the paper; such specks are no holes.
    private static func removeSpecks(_ lab: UnsafeMutableBufferPointer<Int32>, _ w: Int, _ h: Int, _ queue: inout [Int32]) {
        let speck = 14, visited: Int32 = -3
        for seed in 0..<(w * h) where lab[seed] == FaceMap.background {
            var head = 0, tail = 1, touchesEdge = false
            queue[0] = Int32(seed)
            lab[seed] = visited
            while head < tail {
                let i = Int(queue[head]), x = i % w, y = i / w
                head += 1
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { touchesEdge = true }
                func reach(_ j: Int) { if lab[j] == FaceMap.background { lab[j] = visited; queue[tail] = Int32(j); tail += 1 } }
                if x > 0 { reach(i - 1) }
                if x < w - 1 { reach(i + 1) }
                if y > 0 { reach(i - w) }
                if y < h - 1 { reach(i + w) }
            }
            if tail < speck, !touchesEdge { for k in 0..<tail { lab[Int(queue[k])] = FaceMap.ink } }
        }
        for i in 0..<(w * h) where lab[i] == visited { lab[i] = FaceMap.background }
    }

    /// Noise can split one surface into several faces; joins neighbours of the same colour that have no line between them.
    private static func joined(_ map: FaceMap, _ bitmap: Bitmap) -> FaceMap {
        let w = map.width, h = map.height, faces = map.faces
        var contact: [SIMD2<Int32>: (open: Int, closed: Int)] = [:]
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, f = map.labels[i]
            guard f > 0 else { continue }
            for step in [1, w] {
                // Look across up to two pixels of noise.
                var j = i, darkest = 255, lightest = 0, k = 0
                while k < 3 {
                    k += 1
                    if step == 1 ? x + k >= w : y + k >= h { break }
                    j += step
                    let g = map.labels[j]
                    if g == f || g == FaceMap.background { break }
                    if g > 0 {
                        let p = faces[Int(f) - 1], q = faces[Int(g) - 1]
                        if p.color.distance(to: q.color) <= 11 {
                            let key = SIMD2(min(f, g), max(f, g)), slack = max(9, p.color.luma / 9)
                            // Lines are dark, but light on black plastic.
                            let isOpen = darkest >= min(p.color.luma, q.color.luma) - slack && lightest <= max(p.color.luma, q.color.luma) + slack
                            contact[key, default: (0, 0)].open += isOpen ? 1 : 0
                            contact[key, default: (0, 0)].closed += isOpen ? 0 : 1
                        }
                        break
                    }
                    darkest = min(darkest, bitmap.pixels[j].luma); lightest = max(lightest, bitmap.pixels[j].luma)
                }
            }
        } }
        var parent = Array(0..<faces.count)
        func root(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        var changed = false
        for (key, c) in contact.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) where c.open >= 5 && c.open > 3 * c.closed {
            let a = root(Int(key.x) - 1), b = root(Int(key.y) - 1)
            if a != b { parent[max(a, b)] = min(a, b); changed = true }
        }
        guard changed else { return map }
        var number = [Int32](repeating: 0, count: faces.count), sums: [(r: Int, g: Int, b: Int)] = [], out: [Face] = []
        for i in faces.indices {
            let r = root(i), f = faces[i]
            if r == i { out.append(f); number[i] = Int32(out.count); sums.append((Int(f.color.r) * f.area, Int(f.color.g) * f.area, Int(f.color.b) * f.area)); continue }
            let k = Int(number[r]) - 1, o = out[k].bounds, b = f.bounds, x = min(o.x, b.x), y = min(o.y, b.y)
            number[i] = number[r]
            out[k].bounds = PixelRect(x: x, y: y, width: max(o.maxX, b.maxX) - x, height: max(o.maxY, b.maxY) - y)
            out[k].area += f.area
            sums[k].r += Int(f.color.r) * f.area; sums[k].g += Int(f.color.g) * f.area; sums[k].b += Int(f.color.b) * f.area
            out[k].color = RGB(UInt8(sums[k].r / out[k].area), UInt8(sums[k].g / out[k].area), UInt8(sums[k].b / out[k].area))
        }
        return FaceMap(width: w, height: h, labels: map.labels.map { $0 > 0 ? number[Int($0) - 1] : $0 }, faces: out)
    }
}
