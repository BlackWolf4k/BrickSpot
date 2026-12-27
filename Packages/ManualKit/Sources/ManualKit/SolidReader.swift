import Foundation

extension PartSolid {
    /// Pixels of outline ink that belong to a face.
    private static let border = 1

    /// Rebuilds the body from a part's picture. Nil when no straight body looks like the picture.
    static func read(_ picture: PartPicture, faces: FaceMap, groups: PieceGroups, resolution: Float) -> PartSolid? {
        let w = picture.bitmap.width, h = picture.bitmap.height
        let camera = groups.camera, view = Projection(camera)
        let normals: [(plane: Plane, axis: Int, sign: Float)] = [(.top, 2, 1), (.left, 0, -1), (.right, 1, -1)]
        let studFaces = faces.faces.indices.filter { groups.isStud[$0] != nil }
        // Pixels that studs explain, whatever the body looks like.
        var studArea = [Bool](repeating: false, count: w * h)
        for i in studFaces {
            let s = groups.isStud[i]!, n = normals.first { $0.plane == s }!, f = faces.faces[i].bounds
            var up = SIMD3<Float>.zero
            up[n.axis] = n.sign
            let rise = view(up) * View.studHeight, (e1, e2) = camera.axes(s), det = e1.x * e2.y - e1.y * e2.x
            let c = SIMD2(Float(f.x) + Float(f.width) / 2, Float(f.y) + Float(f.height) / 2)
            for y in max(0, f.y - 14)..<min(h, f.maxY + 14) { for x in max(0, f.x - 14)..<min(w, f.maxX + 14) {
                for t in stride(from: Float(0), through: 1, by: 0.2) {
                    let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - c + rise * t
                    let a = (q.x * e2.y - q.y * e2.x) / det, b = (e1.x * q.y - e1.y * q.x) / det
                    if a * a + b * b < 2.75 * 2.75 { studArea[y * w + x] = true; break }
                }
            } }
        }

        var best: PartSolid?, bestShift = SIMD2<Float>.zero
        for n in normals {
            // The profile is the largest face that looks along the axis, or several that studs have cut apart.
            let candidates = groups.surfaces.indices.filter { groups.surfaces[$0].shape?.plane == n.plane && groups.surfaces[$0].area > Int(3 * resolution * resolution) }.sorted { groups.surfaces[$0].area > groups.surfaces[$1].area }
            guard let largest = candidates.first, groups.surfaces[largest].area > Int(12 * resolution * resolution) else { continue }
            let shade = groups.surfaces[largest].color, alike = candidates.filter { groups.surfaces[$0].color.distance(to: shade) <= 10 }
            var variants = [[largest]]
            if alike.count > 1 { variants.append(alike) }
            if candidates.count > 1, groups.surfaces[candidates[1]].area * 3 > groups.surfaces[largest].area { variants.append([candidates[1]]) }
            for variant in variants { for asBox in [true, false] {
                guard let (profile, corner) = profile(of: Set(variant), axis: n.axis, faces: faces, groups: groups, view: view, asBox: asBox, resolution: resolution) else { continue }
                let (u, v) = plane(of: n.axis), e1 = [view.axes.0, view.axes.1, view.axes.2][u], e2 = [view.axes.0, view.axes.1, view.axes.2][v], det = e1.x * e2.y - e1.y * e2.x
                var outward = SIMD3<Float>.zero
                outward[n.axis] = n.sign
                let push = -view(outward)
                // The front face as pixels, then the body as it grows longer and longer.
                var cap: [Int32] = []
                for y in 0..<h { for x in 0..<w {
                    let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - corner
                    let a = (q.x * e2.y - q.y * e2.x) / det, b = (e1.x * q.y - e1.y * q.x) / det
                    if profile.contains(Int((a / Profile.cell).rounded(.down)), Int((b / Profile.cell).rounded(.down))) { cap.append(Int32(y * w + x)) }
                } }
                guard cap.count > 20 else { continue }
                var body = studArea
                var missing = 0, extra = 0
                for i in 0..<(w * h) { if picture.mask[i], !body[i] { missing += 1 }; if body[i], !picture.mask[i] { extra += 0 } }
                var bestLength: Float = 0, bestCost = Int.max, length: Float = 0
                while length < 132 {
                    let dx = Int((push.x * length).rounded()), dy = Int((push.y * length).rounded())
                    var isOutside = true
                    for i in cap {
                        let x = Int(i) % w + dx, y = Int(i) / w + dy
                        guard x >= 0, y >= 0, x < w, y < h else { extra += 1; continue }
                        isOutside = false
                        let j = y * w + x
                        if !body[j] { body[j] = true; if picture.mask[j] { missing -= 1 } else { extra += 1 } }
                    }
                    if missing + extra < bestCost { bestCost = missing + extra; bestLength = length }
                    if isOutside || extra > bestCost + 400 { break }
                    length += 0.2
                }
                guard bestLength > 0.8 else { continue }
                // Outline ink makes everything about half a line larger all around.
                var solid = PartSolid(axis: n.axis, length: max(1.2, bestLength - 0.2), profile: profile)
                var origin = SIMD3<Float>.zero
                if n.sign > 0 { origin[n.axis] = solid.length }
                // Page position of the part's origin.
                let shift = corner - view(origin)
                let base = Float(groups.surfaces[variant[0]].color.luma) / camera.shade(n.plane)
                solid.misfit = solid.compare(with: picture, faces: faces, camera: camera, topLuma: base, view: view, shift: shift, studArea: studArea, resolution: resolution)
                // Parts are whole studs long and wide; other sizes hint at a slanted face taken for a straight one.
                for k in 0..<2 where solid.size[k] > 4.5 && abs(solid.size[k] - max(1, (solid.size[k] / View.stud).rounded()) * View.stud) > 1.6 { solid.misfit += 0.012 }
                if solid.misfit < (best?.misfit ?? 1) - 0.004 { best = solid; bestShift = shift }
            } }
        }
        guard var solid = best else { return nil }
        // Stand every stud on the surface that is visible at its foot.
        for i in studFaces {
            let s = groups.isStud[i]!, n = normals.first { $0.plane == s }!, f = faces.faces[i].bounds
            var up = SIMD3<Float>.zero
            up[n.axis] = n.sign
            let c = SIMD2(Float(f.x) + Float(f.width) / 2, Float(f.y) + Float(f.height) / 2) - view(up) * View.studHeight - bestShift
            // It must face the way the stud points; a hit on a side wall means the stud was measured badly.
            guard let p = solid.surface(at: c, view: view), !solid.contains(p + up * 0.7) else { continue }
            let (u, v) = plane(of: n.axis)
            guard p[u] > 2, p[v] > 2, p[u] < solid.size[u] - 2, p[v] < solid.size[v] - 2 else { continue }
            solid.studs.append(Stud(foot: p, axis: n.axis, sign: n.sign))
        }
        solid.completeStuds(picture, view: view, shift: bestShift)
        return solid
    }

    /// Studs stand in rows, 8 mm apart. Where one seems to be missing, the picture is compared with a stud that was found.
    private mutating func completeStuds(_ picture: PartPicture, view: Projection, shift: SIMD2<Float>) {
        guard !studs.isEmpty else { return }
        let w = picture.bitmap.width, h = picture.bitmap.height, plastic = picture.mainColor
        for s in studs {
            let (u, v) = Self.plane(of: s.axis)
            var e1 = SIMD3<Float>.zero, e2 = e1, up = e1
            e1[u] = 1; e2[v] = 1; up[s.axis] = s.sign
            let p1 = view(e1), p2 = view(e2), rise = view(up) * View.studHeight, det = p1.x * p2.y - p1.y * p2.x, home = view(s.foot) + shift
            // The stud's own pixels, and how clearly they stand out from the surface around them.
            var stamp: [(SIMD2<Float>, RGB)] = [], contrast = 0
            for y in -40...40 { for x in -40...40 {
                let q = SIMD2(Float(x), Float(y))
                guard [Float(0), 0.25, 0.5, 0.75, 1].contains(where: { t in
                    let r = q - rise * t, a = (r.x * p2.y - r.y * p2.x) / det, b = (p1.x * r.y - p1.y * r.x) / det
                    return a * a + b * b < View.studRadius * View.studRadius
                }) else { continue }
                let i = Int(home.x) + x, j = Int(home.y) + y
                guard i >= 0, j >= 0, i < w, j < h else { continue }
                stamp.append((q, picture.bitmap[i, j]))
                contrast += picture.bitmap[i, j].distance(to: plastic)
            } }
            guard stamp.count > 60, contrast > 15 * stamp.count else { continue }
            for i in -16...16 { for j in -16...16 where i != 0 || j != 0 {
                var foot = s.foot
                foot[u] += Float(i) * View.stud; foot[v] += Float(j) * View.stud
                guard foot[u] > 2, foot[v] > 2, foot[u] < size[u] - 2, foot[v] < size[v] - 2,
                      !studs.contains(where: { let d = $0.foot - foot; return $0.axis == s.axis && (d * d).sum() < 9 }) else { continue }
                let there = view(foot) + shift
                // Printing puts it up to a pixel off.
                let isThere = [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)].contains { dx, dy in
                    var different = 0
                    for (q, color) in stamp {
                        let x = Int(there.x) + Int(q.x) + dx, y = Int(there.y) + Int(q.y) + dy
                        guard x >= 0, y >= 0, x < w, y < h else { return false }
                        different += picture.bitmap[x, y].distance(to: color)
                    }
                    return different * 2 < contrast
                }
                if isThere { studs.append(Stud(foot: foot, axis: s.axis, sign: s.sign)) }
            } }
        }
    }

    private func contains(_ p: SIMD3<Float>) -> Bool {
        let (u, v) = Self.plane(of: axis), h = Profile.cell
        return p[axis] >= 0 && p[axis] <= length && profile.contains(Int((p[u] / h).rounded(.down)), Int((p[v] / h).rounded(.down)))
    }

    /// The point of the body that is visible at a page position (relative to the part's origin).
    func surface(at q: SIMD2<Float>, view: Projection) -> SIMD3<Float>? {
        let start = view.lift(q), d = view.toViewer, (u, v) = Self.plane(of: axis), h = Profile.cell
        let t0 = (0 - start[axis]) / d[axis], t1 = (length - start[axis]) / d[axis]
        var t = max(t0, t1)
        while t >= min(t0, t1) {
            let p = start + d * t
            if profile.contains(Int((p[u] / h).rounded(.down)), Int((p[v] / h).rounded(.down))) { return p }
            t -= 0.1
        }
        return nil
    }

    /// Share of the picture where body and picture disagree by more than the width of a line, or where the light falls differently.
    private func compare(with picture: PartPicture, faces: FaceMap, camera: Camera, topLuma: Float, view: Projection, shift: SIMD2<Float>, studArea: [Bool], resolution: Float) -> Float {
        let w = picture.bitmap.width, h = picture.bitmap.height, drawn = PartView(self, view, mirrored: false)
        var mine = studArea
        let dx = Int((shift.x - drawn.origin.x).rounded()), dy = Int((shift.y - drawn.origin.y).rounded())
        var outside = 0, wrongLight = 0
        let expected: [Float] = [0, topLuma, topLuma * camera.shade(.left), topLuma * camera.shade(.right), 0, 0, 0]
        for y in 0..<drawn.height { for x in 0..<drawn.width {
            let kind = Int(drawn.kinds[y * drawn.width + x]), i = x + dx, j = y + dy
            guard kind != 0 else { continue }
            guard i >= 0, j >= 0, i < w, j < h else { outside += 1; continue }
            mine[j * w + i] = true
            let f = Int(faces.labels[j * w + i])
            if f > 0, expected[kind] > 0, faces.faces[f - 1].area > 60, faces.faces[f - 1].color.luma >= InkMap.inkLuma, !studArea[j * w + i],
               abs(Float(faces.faces[f - 1].color.luma) - expected[kind]) > max(4, expected[kind] * 0.034) { wrongLight += 1 }
        } }
        let r = Int((1.4 * resolution).rounded()), total = picture.mask.lazy.filter { $0 }.count
        let a = Distance.toOutside(mine, w, h), b = Distance.toOutside(picture.mask, w, h)
        var bad = max(0, outside - 2 * (w + h)) + wrongLight / 2
        for i in 0..<(w * h) { if a[i] > r, !picture.mask[i] { bad += 1 }; if b[i] > r, !mine[i] { bad += 1 } }
        return Float(bad) / Float(max(1, total))
    }

    /// Reads a face of the picture as a flat region in millimetres, and the page position of its zero corner.
    private static func profile(of surfaces: Set<Int>, axis: Int, faces: FaceMap, groups: PieceGroups, view: Projection, asBox: Bool, resolution: Float) -> (Profile, SIMD2<Float>)? {
        let w = faces.width, h = faces.height, (u, v) = plane(of: axis), all = [view.axes.0, view.axes.1, view.axes.2]
        let e1 = all[u], e2 = all[v], det = e1.x * e2.y - e1.y * e2.x, cell = Profile.cell
        var mine = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) { let f = Int(faces.labels[i]); if f > 0, let s = groups.surfaceOfFace[f - 1], surfaces.contains(s) { mine[i] = true } }
        let grown = Distance.grown(mine, w, h, by: Self.border)
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for y in 0..<h { for x in 0..<w where grown[y * w + x] {
            let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
            let p = SIMD2((q.x * e2.y - q.y * e2.x) / det, (e1.x * q.y - e1.y * q.x) / det)
            low = SIMD2(min(low.x, p.x), min(low.y, p.y)); high = SIMD2(max(high.x, p.x), max(high.y, p.y))
        } }
        guard low.x < high.x else { return nil }
        let pw = Int(((high.x - low.x) / cell).rounded()), ph = Int(((high.y - low.y) / cell).rounded())
        guard pw > 1, ph > 1, pw < 700, ph < 700 else { return nil }
        var p = Profile(width: pw, height: ph, cells: [Bool](repeating: false, count: pw * ph))
        for j in 0..<ph { for i in 0..<pw {
            let a = low.x + (Float(i) + 0.5) * cell, b = low.y + (Float(j) + 0.5) * cell, q = e1 * a + e2 * b
            let x = Int(q.x), y = Int(q.y)
            if q.x >= 0, q.y >= 0, x < w, y < h { p.cells[j * pw + i] = grown[y * w + x] }
        } }
        if asBox {
            // Straight parts come in whole studs and plates.
            func snapped(_ value: Float, _ axis: Int) -> Float {
                let unit: Float = axis == 2 ? View.plate : View.stud, whole = (value / unit).rounded() * unit
                return whole > 0 && abs(value - whole) < (axis == 2 ? 0.7 : 1.3) ? whole : value
            }
            let exact = SIMD2(snapped(p.size.x, u), snapped(p.size.y, v))
            low += (SIMD2(Float(pw), Float(ph)) * cell - exact) / 2
            p.width = Int((exact.x / cell).rounded()); p.height = Int((exact.y / cell).rounded())
            p.cells = [Bool](repeating: true, count: p.width * p.height)
        } else {
            // Studs stand in front of the surface; close the gaps they leave, and any holes.
            p.close(by: surfaces.contains { groups.surfaces[$0].studs > 0 } || surfaces.count > 1 ? 7 : 3)
        }
        return (p, e1 * low.x + e2 * low.y)
    }
}

extension PartSolid.Profile {
    /// Fills holes and dents narrower than twice the given number of cells.
    mutating func close(by r: Int) {
        let m = r + 1, w = width + 2 * m, h = height + 2 * m
        var big = [Bool](repeating: false, count: w * h)
        for j in 0..<height { for i in 0..<width { big[(j + m) * w + i + m] = cells[j * width + i] } }
        let wide = Distance.grown(big, w, h, by: r)
        let depth = Distance.toOutside(wide, w, h)
        // What cannot be reached from outside is a hole.
        var outside = [Bool](repeating: false, count: w * h), stack = [0]
        outside[0] = true
        while let k = stack.popLast() {
            let x = k % w, y = k / w
            for (a, b) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where a >= 0 && b >= 0 && a < w && b < h && !outside[b * w + a] && depth[b * w + a] <= r { outside[b * w + a] = true; stack.append(b * w + a) }
        }
        for j in 0..<height { for i in 0..<width { cells[j * width + i] = !outside[(j + m) * w + i + m] } }
    }
}

/// Distances inside flat regions, in pixels.
enum Distance {
    /// How far each inside pixel is from the nearest outside pixel (diagonal steps count about 1.4); beyond the edge is outside.
    static func toOutside(_ inside: [Bool], _ w: Int, _ h: Int) -> [Int] {
        // Chamfer distance in thirds.
        var d = inside.map { $0 ? Int32(1 << 20) : 0 }
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<h { for x in 0..<w where d[y * w + x] > 0 {
                let i = y * w + x
                var v = d[i]
                v = min(v, x > 0 ? d[i - 1] + 3 : 3, y > 0 ? d[i - w] + 3 : 3)
                if x > 0, y > 0 { v = min(v, d[i - w - 1] + 4) }
                if x < w - 1, y > 0 { v = min(v, d[i - w + 1] + 4) }
                d[i] = v
            } }
            for y in (0..<h).reversed() { for x in (0..<w).reversed() where d[y * w + x] > 0 {
                let i = y * w + x
                var v = d[i]
                v = min(v, x < w - 1 ? d[i + 1] + 3 : 3, y < h - 1 ? d[i + w] + 3 : 3)
                if x < w - 1, y < h - 1 { v = min(v, d[i + w + 1] + 4) }
                if x > 0, y < h - 1 { v = min(v, d[i + w - 1] + 4) }
                d[i] = v
            } }
        }
        return d.map { Int($0 + 1) / 3 }
    }

    /// The region with a border of the given width added.
    static func grown(_ inside: [Bool], _ w: Int, _ h: Int, by r: Int) -> [Bool] {
        // Pad so that the picture's edge does not count as something to keep away from.
        let m = r + 1, bw = w + 2 * m, bh = h + 2 * m
        var out = [Bool](repeating: true, count: bw * bh)
        for y in 0..<h { for x in 0..<w where inside[y * w + x] { out[(y + m) * bw + x + m] = false } }
        let d = toOutside(out, bw, bh)
        var result = inside
        for y in 0..<h { for x in 0..<w where !inside[y * w + x] { result[y * w + x] = d[(y + m) * bw + x + m] <= r && d[(y + m) * bw + x + m] > 0 } }
        return result
    }
}
