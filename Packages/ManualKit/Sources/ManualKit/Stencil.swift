import BrickParts
import Foundation

/// A part seen from one side, reduced to what laying it over a drawing needs.
struct Stencil: Sendable {
    /// A pixel well inside one side of the part, away from every edge.
    struct Sample: Sendable { var x: Int16, y: Int16, kind: UInt8, luma: UInt8 }

    let width: Int, height: Int
    let samples: [Sample]
    /// True where the part may reach, with some tolerance around its outline.
    let reach: [Bool]
    /// How far each pixel is from the nearest line that a drawing of the part would show; empty if unknown.
    let room: [UInt8]
    /// Points on lines inside the outline.
    let lines: [SIMD2<Int16>]
    /// Bounding boxes of the whole part (kind 0) and of its straight sides.
    let boxes: [(kind: UInt8, box: PixelRect)]
    /// Pixels inside the outline.
    let area: Int
    /// Standing the way it is shown in the parts box, studs up.
    let isUpright: Bool
    /// The underside can be seen.
    let showsUnderside: Bool
    /// Made from the part's true shape.
    let isExact: Bool
    /// Taken from the part's picture instead of its body.
    let isPicture: Bool
    /// Where its corner lies in the picture it was made from.
    let corner: SIMD2<Int>

    /// How much less likely this view is than the part standing upright. Undersides are hollow in reality, which only exact shapes show.
    var rarity: Float { (isUpright ? 0 : 0.35) + (showsUnderside ? isExact ? 0.5 : 3 : 0) + (isPicture ? 0.2 : 0) }

    /// One pixel in this many squared is compared.
    static let grain = 2

    init(_ view: PartView, lumas: [UInt8]? = nil, isUpright: Bool, showsUnderside: Bool = false, isPicture: Bool = false, isExact: Bool = false, tolerance fixed: Int? = nil) {
        self.showsUnderside = showsUnderside
        self.isExact = isExact
        // Trim to the part, leaving room for the tolerance.
        var left = view.width, right = -1, top = view.height, bottom = -1
        for y in 0..<view.height { for x in 0..<view.width where view.kinds[y * view.width + x] != 0 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) } }
        guard right >= left else { width = 0; height = 0; samples = []; reach = []; room = []; lines = []; boxes = []; area = 0; corner = SIMD2(0, 0); self.isUpright = isUpright; self.isPicture = isPicture; return }
        // Large parts show the drawing's slight perspective, so they get a little more room.
        let extent = max(right - left, bottom - top), tolerance = fixed ?? 2 + (extent + 50) / 250, m = tolerance + 1
        corner = SIMD2(left - m, top - m)
        let w = right - left + 1 + 2 * m, h = bottom - top + 1 + 2 * m
        var kinds = [UInt8](repeating: 0, count: w * h), light = [UInt8](repeating: 0, count: w * h)
        for y in top...bottom { for x in left...right {
            let k = (y - top + m) * w + x - left + m
            kinds[k] = view.kinds[y * view.width + x]
            if let lumas { light[k] = lumas[y * view.width + x] }
        } }
        width = w; height = h
        reach = Distance.grown(kinds.map { $0 != 0 }, w, h, by: tolerance)
        area = kinds.lazy.filter { $0 != 0 }.count
        var found: [Sample] = [], sides: [(kind: UInt8, box: PixelRect)] = [(0, PixelRect(x: m, y: m, width: right - left + 1, height: bottom - top + 1))]
        for kind in [PartView.Kind.top, PartView.Kind.left, PartView.Kind.right, PartView.Kind.slanted, PartView.Kind.cap, PartView.Kind.stem] {
            let mine = kinds.map { $0 == kind }
            guard mine.contains(true) else { continue }
            let depth = Distance.toOutside(mine, w, h), least = kind == PartView.Kind.stem ? 1 : 2
            var x0 = w, x1 = -1, y0 = h, y1 = -1
            for y in 0..<h { for x in 0..<w where mine[y * w + x] {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                if depth[y * w + x] > least, x % Self.grain == 0, y % Self.grain == 0 { found.append(Sample(x: Int16(x), y: Int16(y), kind: kind, luma: light[y * w + x])) }
            } }
            if kind <= PartView.Kind.right { sides.append((kind, PixelRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1))) }
        }
        samples = found
        boxes = sides
        // Without exact edges, lines are where one side ends and another begins.
        var isLine = [Bool](repeating: false, count: w * h)
        if !isPicture { for y in 0..<(h - 1) { for x in 0..<(w - 1) where kinds[y * w + x] != 0 {
            let k = y * w + x, vx = x + left - m, vy = y + top - m
            isLine[k] = view.lines.isEmpty ? kinds[k] != kinds[k + 1] || kinds[k] != kinds[k + w] : view.lines[vy * view.width + vx]
        } } }
        room = isPicture ? [] : Distance.toOutside(kinds.indices.map { kinds[$0] != 0 && !isLine[$0] }, w, h).map { UInt8(min(255, $0)) }
        var inner: [SIMD2<Int16>] = []
        if !isPicture { for y in 2..<max(3, h - 2) { for x in 2..<max(3, w - 2) where isLine[y * w + x] && (x + y) % 2 == 0 {
            var isInside = true
            for yy in y - 2...y + 2 { for xx in x - 2...x + 2 where kinds[yy * w + xx] == 0 { isInside = false } }
            if isInside { inner.append(SIMD2(Int16(x), Int16(y))) }
        } } }
        lines = inner
        self.isUpright = isUpright
        self.isPicture = isPicture
    }
}

/// Every way a part can look in a building drawing, made when first needed.
final class StencilStore: @unchecked Sendable {
    struct Part: Sendable { var picture: PartPicture, solid: PartSolid?, mesh: Mesh? = nil, isClear = false }

    /// The exact shapes, for parts that have one.
    let sights: SightStore
    /// Parts one can see through.
    let isClear: [Bool]
    private let parts: [Part], scale: Float, resolution: Float
    private let lock = NSLock()
    private var made: [Int: [Stencil]] = [:]

    init(parts: [Part], resolution: Float, scale: Float) { self.parts = parts; self.resolution = resolution; self.scale = scale; sights = SightStore(parts.map(\.mesh), pictures: parts.map(\.picture), resolution: resolution); isClear = parts.map(\.isClear) }

    /// `zoom` is how much larger than usual the drawing is; it is rounded to whole steps of 2 %.
    func stencils(of entry: Int, mirrored: Bool, zoom: Float) -> [Stencil] {
        let step = Int((zoom * 50).rounded()), key = (entry * 2 + (mirrored ? 1 : 0)) * 200 + min(199, step)
        if let ready = lock.withLock({ made[key] }) { return ready }
        let new = make(parts[entry], camera: Camera(scale: scale * Float(step) / 50, mirrored: mirrored))
        return lock.withLock { if let other = made[key] { return other }; made[key] = new; return new }
    }

    private func make(_ part: Part, camera: Camera) -> [Stencil] {
        var out: [Stencil] = []
        if part.mesh != nil || part.solid != nil {
            var views: [PartView] = []
            let turns = Rotation.all.map { ($0, Projection(camera, rotation: $0)) }
            // Symmetric parts look the same after some turns; the more usual one counts.
            for (r, p) in turns.filter({ $0.1.toViewer.z > 0 }) + turns.filter({ $0.1.toViewer.z <= 0 }) {
                let v = part.mesh.map { PartView($0, p, mirrored: camera.mirrored) } ?? PartView(part.solid!, p, mirrored: camera.mirrored)
                if views.contains(where: { Self.isSame($0, v) }) { continue }
                views.append(v)
                out.append(Stencil(v, isUpright: r.isUpright, showsUnderside: p.toViewer.z <= 0, isExact: part.mesh != nil))
            }
        }
        // Parts that are no simple body are at least known from the side the parts box shows.
        if part.mesh == nil, (part.solid?.misfit ?? 1) > 0.025 { out.append(picture(part.picture, camera: camera)) }
        return out.filter { !$0.samples.isEmpty }
    }

    private static func isSame(_ a: PartView, _ b: PartView) -> Bool {
        guard abs(a.width - b.width) <= 1, abs(a.height - b.height) <= 1 else { return false }
        var different = 0, total = 0
        for y in stride(from: 0, to: min(a.height, b.height), by: 2) { for x in stride(from: 0, to: min(a.width, b.width), by: 2) {
            let p = a.kinds[y * a.width + x], q = b.kinds[y * b.width + x]
            if p != 0 || q != 0 { total += 1; if p != q { different += 1 } }
        } }
        return different * 25 < total
    }

    /// The part's own picture at the size of the drawing; seen from the other side it is flipped, which is right for symmetric parts.
    private func picture(_ p: PartPicture, camera: Camera) -> Stencil {
        let faces = FaceSegmenter.segment(p.bitmap, background: p.background), map = InkMap(p.bitmap, faces: faces, overlays: false)
        let groups = PieceGrouper.group(faces: faces, map: map, graph: FaceGraph(faces: faces, map: map), scale: resolution, mirrored: false, line: 1.8 * resolution)
        let w = p.bitmap.width, h = p.bitmap.height, f = camera.scale / resolution
        let width = max(1, Int((Float(w) * f).rounded())), height = max(1, Int((Float(h) * f).rounded()))
        var view = PartView(width: width, height: height, kinds: [UInt8](repeating: 0, count: width * height)), lumas = view.kinds
        for y in 0..<height { for x in 0..<width {
            let i = min(h - 1, Int((Float(y) + 0.5) / f)) * w + min(w - 1, Int((Float(camera.mirrored ? width - 1 - x : x) + 0.5) / f)), k = y * width + x
            guard p.mask[i] else { continue }
            let face = Int(faces.labels[i])
            guard face > 0, faces.faces[face - 1].color.luma >= InkMap.inkLuma else { view.kinds[k] = PartView.Kind.stem; continue }
            if groups.isStud[face - 1] == .top { view.kinds[k] = PartView.Kind.cap; continue }
            view.kinds[k] = PartView.Kind.slanted
            if !camera.mirrored, faces.faces[face - 1].area > 40 { lumas[k] = UInt8(faces.faces[face - 1].color.luma) }
        } }
        return Stencil(view, lumas: lumas, isUpright: true, isPicture: true)
    }
}
