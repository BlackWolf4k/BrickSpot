import Foundation

/// The separate parts of a drawing: usually the model, and pieces that still float next to it on their way to their place.
struct Islands: Sendable {
    /// Island per pixel, numbered from the largest; -1 is paper, an arrow, or too small to matter.
    let labels: [Int16]
    /// Number of pixels of each island.
    let areas: [Int]

    static let smallest = 60

    init(faces: FaceMap, map: InkMap, graph: FaceGraph) {
        let w = faces.width, h = faces.height, n = w * h
        var raw = [Int32](repeating: -1, count: n), sizes: [Int] = [], stack: [Int32] = []
        for seed in 0..<n where raw[seed] < 0 && graph.nearest[seed] > 0 && !map.overlay[seed] {
            let id = Int32(sizes.count)
            var size = 0
            raw[seed] = id
            stack.append(Int32(seed))
            while let c = stack.popLast() {
                let i = Int(c), x = i % w, y = i / w
                size += 1
                for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) {
                    let j = yy * w + xx
                    if raw[j] < 0, graph.nearest[j] > 0, !map.overlay[j] { raw[j] = id; stack.append(Int32(j)) }
                } }
            }
            sizes.append(size)
        }
        let order = sizes.indices.filter { sizes[$0] >= Self.smallest }.sorted { sizes[$0] > sizes[$1] }
        var number = [Int16](repeating: -1, count: sizes.count)
        for (k, i) in order.enumerated() { number[i] = Int16(k) }
        labels = raw.map { $0 >= 0 ? number[Int($0)] : -1 }
        areas = order.map { sizes[$0] }
    }
}
