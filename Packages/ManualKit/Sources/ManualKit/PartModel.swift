import BrickParts
import Foundation

/// What is known about a part's solid shape from its single picture in the parts box.
struct PartModel: Sendable {
    struct Side: Sendable { var size: SIMD2<Float>, fill: Float, studs: Int }

    /// The three visible sides; missing for rounded or slanted ones.
    var top: Side?
    var left: Side?
    var right: Side?
    /// Average colour of the visible plastic, brightest areas first.
    var colors: [RGB]
    /// The part as a body that can be looked at from any side, if its picture shows a simple one.
    var solid: PartSolid?
    /// Brightness of the part's top side, worked out from another side where the top is not flat; 0 when unknown.
    var light: Float = 0

    /// The exact shape and the name from the part library.
    var mesh: Mesh?, name: String?
    /// One can see through the plastic, so whatever lies behind it shows in the drawings.
    var isClear = false

    /// The shape is known well enough to be trusted from other sides too.
    var hasKnownBody: Bool { mesh != nil || (solid?.misfit ?? 1) < 0.05 }

    init(picture: PartPicture, resolution: Float) {
        let faces = FaceSegmenter.segment(picture.bitmap, background: picture.background)
        let map = InkMap(picture.bitmap, faces: faces, overlays: false)
        let groups = PieceGrouper.group(faces: faces, map: map, graph: FaceGraph(faces: faces, map: map), scale: resolution, mirrored: false, line: 1.8 * resolution)
        let limit = Int(18 * resolution * resolution)
        func largest(_ plane: Plane) -> PieceGroups.Surface? { groups.surfaces.filter { $0.shape?.plane == plane && $0.area > limit && $0.shape!.fill > 0.6 }.max { $0.area < $1.area } }
        let t = largest(.top)
        // Sides only count when their shade says they are straight.
        func side(_ plane: Plane) -> Side? {
            guard let s = largest(plane), t.map({ groups.camera.agrees(s.color, plane, $0.color, .top) }) ?? (s.shape!.fill > 0.9) else { return nil }
            return Side(size: s.shape!.size, fill: s.shape!.fill, studs: s.studs)
        }
        top = t.map { Side(size: $0.shape!.size, fill: $0.shape!.fill, studs: $0.studs) }
        left = side(.left)
        right = side(.right)
        var seen: [(RGB, Int)] = []
        for f in faces.faces.sorted(by: { $0.area > $1.area }) where f.area > limit / 2 && f.color.luma >= InkMap.inkLuma {
            if let i = seen.firstIndex(where: { $0.0.distance(to: f.color) < 14 }) { seen[i].1 += f.area } else { seen.append((f.color, f.area)) }
        }
        // Small dark faces are shadows, such as the inside of a hollow stud, not the plastic's colour.
        let main = seen.max { $0.1 < $1.1 }, all = seen.reduce(0) { $0 + $1.1 }
        colors = seen.sorted { $0.1 > $1.1 }.filter { c, area in area * 6 > all || main.map { Float(c.luma) > 0.88 * Float($0.0.luma) } ?? true }.prefix(5).map(\.0)
        if colors.isEmpty { colors = [picture.mainColor] }
        solid = PartSolid.read(picture, faces: faces, groups: groups, resolution: resolution)
        if let t { light = Float(t.color.luma) } else if let s = largest(.right) { light = Float(s.color.luma) / groups.camera.shade(.right) } else if let s = largest(.left) { light = Float(s.color.luma) / groups.camera.shade(.left) }
    }

    /// Smallest colour difference between a face and this part's plastic, allowing for light and shade.
    func colorDistance(to c: RGB) -> Float {
        var best = Float.infinity
        for own in colors {
            let ratio = Float(max(1, c.luma)) / Float(max(1, own.luma))
            // Dark plastic gets a fixed allowance because small absolute differences are large ratios there.
            let light = abs(ratio - 1) < 0.13 || abs(c.luma - own.luma) <= 7
            let tint = abs(Float(c.r) - Float(own.r) * ratio) + abs(Float(c.g) - Float(own.g) * ratio) + abs(Float(c.b) - Float(own.b) * ratio)
            best = min(best, tint + (light ? 0 : 30 + 120 * abs(ratio - 1)))
        }
        return best
    }
}
