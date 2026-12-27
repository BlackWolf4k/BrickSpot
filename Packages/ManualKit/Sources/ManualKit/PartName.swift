import Foundation

/// Plain descriptions for parts, from the part library or their measured shape, and their drawn colour.
enum PartName {
    static func describe(_ model: PartModel, color: RGB) -> String { colorName(color) + " " + (model.name ?? model.solid.flatMap(shapeName) ?? "piece") }

    /// "plate 2 × 4", "tile 1 × 2", "brick 1 × 6", "slope 2 × 2"; nil when the body does not look like the part.
    static func shapeName(_ body: PartSolid) -> String? {
        guard body.misfit < 0.03 else { return nil }
        // Printed lines make things look up to a millimetre longer than they are.
        func studs(_ mm: Float) -> Int? { let n = (mm - 0.3) / View.stud; return n > 0.8 && (-0.17..<0.1).contains(n - n.rounded()) ? Int(n.rounded()) : nil }
        guard let l = studs(body.size.x), let w = studs(body.size.y) else { return nil }
        let size = "\(min(l, w)) × \(max(l, w))", plates = (body.size.z - 0.1) / View.plate
        let up = body.studs.filter { $0.axis == 2 }.count, sideways = body.studs.count - up
        let isFlat = (0.7..<1.3).contains(plates), extra = sideways > 0 ? " with side studs" : "", flat = up == 0 ? "tile " : "plate "
        if body.isBox {
            switch plates {
            case 0.7..<1.3: return flat + size + (up == 0 || up == l * w ? extra : " with \(up) stud\(up == 1 ? "" : "s")")
            case 2.6..<3.3: return "brick " + size + extra
            default: return nil
            }
        }
        let p = body.profile
        if body.axis == 2 {
            // Seen from above it is not a rectangle. How full its four quarters are tells what it is.
            guard isFlat, p.fill > 0.55 else { return nil }
            let quarters = p.quarters.sorted()
            let shape = switch true {
            case quarters[0] > 0.6 && quarters[3] < 0.93 && l == w: "round "
            case quarters[0] < 0.15 && l == w && (up == 0 ? quarters[1] > 0.9 : up * 4 == l * w * 3): "corner "
            default: "angled "
            }
            return shape + flat + size + extra
        }
        // Seen from the side it is not a rectangle: a slope, if its height changes gradually and only goes one way.
        guard sideways == 0, plates > 0.8, plates < 3.4, p.fill > 0.4 else { return nil }
        let heights = (1..<max(2, p.width - 1)).map { i in (0..<p.height).last { p.contains(i, $0) } ?? 0 }, steps = zip(heights, heights.dropFirst()).map { $1 - $0 }
        guard steps.allSatisfy({ abs($0) <= p.height / 3 }) else { return nil }
        return steps.allSatisfy { $0 >= -1 } || steps.allSatisfy { $0 <= 1 } ? "slope " + size : nil
    }

    /// Everyday words for the colours plastic is drawn in.
    private static let names: [(String, RGB)] = [
        ("Black", RGB(44, 44, 44)), ("Dark grey", RGB(71, 71, 71)), ("Dark grey", RGB(116, 118, 118)), ("Light grey", RGB(160, 162, 164)), ("Light grey", RGB(181, 181, 181)), ("White", RGB(240, 241, 242)),
        ("Red", RGB(200, 3, 5)), ("Dark red", RGB(120, 10, 20)), ("Pink", RGB(245, 170, 200)), ("Magenta", RGB(200, 40, 130)),
        ("Orange", RGB(228, 132, 42)), ("Light orange", RGB(249, 152, 54)), ("Dark orange", RGB(200, 98, 21)), ("Rust brown", RGB(158, 86, 53)), ("Yellow", RGB(250, 218, 2)), ("Pale yellow", RGB(250, 230, 140)),
        ("Skin tone", RGB(250, 211, 169)), ("Tan", RGB(213, 194, 133)), ("Tan", RGB(190, 172, 120)), ("Tan", RGB(201, 184, 131)), ("Clear orange", RGB(201, 166, 120)), ("Clear orange", RGB(212, 171, 121)), ("Clear orange", RGB(212, 178, 133)), ("Dark tan", RGB(150, 134, 111)), ("Light brown", RGB(169, 121, 83)), ("Brown", RGB(88, 43, 22)), ("Dark brown", RGB(60, 35, 22)),
        ("Green", RGB(20, 140, 60)), ("Dark green", RGB(10, 70, 40)), ("Bright green", RGB(75, 175, 75)), ("Lime", RGB(165, 200, 40)), ("Olive", RGB(130, 130, 80)), ("Sand green", RGB(110, 145, 125)),
        ("Blue", RGB(20, 90, 180)), ("Dark blue", RGB(25, 45, 90)), ("Light blue", RGB(110, 170, 220)), ("Teal", RGB(10, 140, 140)), ("Sand blue", RGB(110, 130, 150)),
        ("Purple", RGB(80, 45, 130)), ("Lavender", RGB(175, 150, 205)),
    ]

    static func colorName(_ c: RGB) -> String { names.min { $0.1.distance(to: c) < $1.1.distance(to: c) }!.0 }
}
