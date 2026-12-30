import Foundation
import simd

/// The LDraw library of LEGO parts, and which part and colour every LEGO element number stands for.
public final class PartLibrary: @unchecked Sendable {
    /// A part in one colour, as ordered under one number.
    public struct Element: Sendable {
        public let number: String
        /// Design number, such as "3022".
        public let part: String
        /// Colour number, as in `palette`.
        public let color: Int
        /// Name of the file that holds its shape.
        public let file: String
        /// Whether something is printed on it. Such parts have the number of the plain one, a "p", and one more number.
        public var isPrinted: Bool { part.contains(/[0-9a-z]pr?[0-9]/) }
    }

    private let archive: Archive
    private let elements: [Substring: (part: Substring, color: Substring, design: Substring)]
    private let lock = NSLock()
    private var lines: [String: [Line]] = [:]
    /// Red, green and blue of every colour, and whether one can see through it.
    public let palette: [Int: (rgb: SIMD3<Float>, isClear: Bool)]

    /// `folder` holds `LDraw/complete.zip` and `Rebrickable/elements.csv.gz`.
    public init?(folder: URL) {
        guard let archive = Archive(url: folder.appending(path: "LDraw/complete.zip")),
              let table = (try? Data(contentsOf: folder.appending(path: "Rebrickable/elements.csv.gz")))?.gunzipped else { return nil }
        self.archive = archive
        var found: [Substring: (Substring, Substring, Substring)] = [:]
        for row in String(decoding: table, as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst() {
            let c = row.split(separator: ",", omittingEmptySubsequences: false)
            if c.count >= 3 { found[c[0]] = (c[1], c[2], c.count > 3 ? c[3] : "") }
        }
        // Missing in the list: the dark tan tile 2 × 4.
        if found["616428"] == nil { found["616428"] = ("87079", "28", "87079") }
        elements = found
        var colors: [Int: (SIMD3<Float>, Bool)] = [:]
        for l in String(decoding: archive.read("ldraw/LDConfig.ldr") ?? Data(), as: UTF8.self).split(whereSeparator: \.isNewline) {
            let w = l.split(separator: " ")
            guard w.count > 6, w[1] == "!COLOUR", let c = w.firstIndex(of: "CODE").flatMap({ Int(w[$0 + 1]) }), let v = w.firstIndex(of: "VALUE").flatMap({ Int(w[$0 + 1].dropFirst(), radix: 16) }) else { continue }
            colors[c] = (SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)), w.contains("ALPHA"))
        }
        // LEGO's lists count clear orange as 182, LDraw as 57.
        colors[182] = colors[182] ?? colors[57]
        palette = colors
    }

    /// Looks up a number printed in a parts list.
    public func element(_ number: String) -> Element? {
        guard let e = elements[Substring(number)], let color = Int(e.color) else { return nil }
        let part = String(e.part), plain = part.replacing(/(pr|pat|px)\w*$/, with: "")
        // Prints do not change the shape, and moulds only differ in details.
        for f in [part, String(e.design), plain, plain.replacing(/[a-z]$/, with: ""), plain + "a", plain + "b"] where !f.isEmpty && archive.contains("ldraw/parts/\(f).dat") {
            return Element(number: number, part: part, color: color, file: f)
        }
        return nil
    }

    /// "Plate 2 x 4"
    public func title(of file: String) -> String {
        let first = archive.read("ldraw/parts/\(file).dat").map { String(decoding: $0.prefix(200), as: UTF8.self) }?.split(whereSeparator: \.isNewline).first ?? ""
        let title = first.dropFirst(2).split(separator: " ").joined(separator: " ")
        // Renumbered parts only point to their new number.
        if let new = title.wholeMatch(of: /~Moved to (\S+)/)?.output.1, new != file { return self.title(of: String(new)) }
        return title
    }

    /// The title in everyday spelling: "plate 2 × 4", "slope brick 45° 2 × 1".
    public func name(of file: String) -> String { Self.name(from: title(of: file)) }

    static func name(from title: String) -> String {
        var s = title.trimmingCharacters(in: CharacterSet(charactersIn: "~=_ "))
        s = s.replacing(/\s*\([^)]*\)/, with: "").replacing(/,.*$/, with: "").replacing(#/ (Light )?Type \d+/#, with: "").replacing(#/ with Groove$/#, with: "")
        s = s.replacing(#/^(Slope (?:Brick|Plate)) (\d+) /#) { "\($0.output.1) \($0.output.2)° " }
        s = s.replacing(#/(\d) x (?=\d)/#) { "\($0.output.1) × " }.replacing("0.667", with: "⅔").replacing("0.333", with: "⅓")
        // The first detail tells enough, unless many parts share it.
        s = s.replacing(#/ with (?:Friction|Groove)(?= with )/#, with: "")
        let parts = s.split(separator: " with ", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count > 2 { s = parts[..<2].joined(separator: " with ") }
        return s.split(separator: " ").map { ["Technic", "Minifig"].contains($0) ? String($0) : $0.lowercased() }.joined(separator: " ")
    }

    // MARK: Geometry

    private enum Line {
        case file(String, Int32, simd_float4x4)
        case surface(Int32, [SIMD3<Float>])
        case edge(SIMD3<Float>, SIMD3<Float>)
    }

    public func mesh(_ file: String) -> Mesh? {
        var mesh = Mesh()
        // LDraw counts in 0.4 mm, and its y points down.
        let toMillimetres = simd_float4x4(rows: [SIMD4(0.4, 0, 0, 0), SIMD4(0, 0, 0.4, 0), SIMD4(0, -0.4, 0, 0), SIMD4(0, 0, 0, 1)])
        add("\(file).dat", 16, toMillimetres, .body, to: &mesh, depth: 0)
        return mesh.corners.isEmpty ? nil : mesh
    }

    private func add(_ name: String, _ color: Int32, _ place: simd_float4x4, _ role: Mesh.Role, to mesh: inout Mesh, depth: Int) {
        guard depth < 24 else { return }
        func at(_ v: SIMD3<Float>) -> SIMD3<Float> { let r = place * SIMD4(v, 1); return SIMD3(r.x, r.y, r.z) }
        for line in read(name) {
            switch line {
            case .file(let f, let c, let m):
                let isStud = Self.isStud(f), there = place * m
                if isStud, role != .stud, Self.isClosedStud(f) {
                    let foot = there * SIMD4(0, 0, 0, 1), top = there * SIMD4(0, -1, 0, 1), up = SIMD3(top.x - foot.x, top.y - foot.y, top.z - foot.z)
                    mesh.studs.append((SIMD3(foot.x, foot.y, foot.z), simd_normalize(up)))
                }
                add(f, c == 16 ? color : c, there, role == .stud || isStud ? .stud : .body, to: &mesh, depth: depth + 1)
            case .surface(let c, let p):
                let q = p.map(at)
                for k in 1..<(q.count - 1) { mesh.corners += [q[0], q[k], q[k + 1]]; mesh.colors.append(c == 16 ? color : c); mesh.roles.append(role) }
            case .edge(let a, let b): mesh.edges += [at(a), at(b)]
            }
        }
    }

    /// Studs that other parts go on, as opposed to the tubes underneath, which have similar names.
    private static func isStud(_ file: String) -> Bool {
        let name = file.lowercased().replacingOccurrences(of: "\\", with: "/").split(separator: "/").last ?? ""
        return name.wholeMatch(of: /(stud|studa|stud2|stud2a|stud6|stud6a|stud9|stud10|stud13|stud15|stud17|stud17a|stud26|studel|studh|studhl|studhr|studp01|stud2?-logo\d?)\.dat/) != nil
    }

    private static func isClosedStud(_ file: String) -> Bool {
        file.lowercased().replacingOccurrences(of: "\\", with: "/").split(separator: "/").last?.wholeMatch(of: /(stud|studp01|stud-logo\d?)\.dat/) != nil
    }

    private func read(_ name: String) -> [Line] {
        let key = name.lowercased().replacingOccurrences(of: "\\", with: "/")
        if let known = lock.withLock({ lines[key] }) { return known }
        var out: [Line] = []
        if let data = ["ldraw/parts/", "ldraw/p/"].lazy.compactMap({ self.archive.read($0 + key) }).first {
            for l in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let w = l.split(whereSeparator: { $0 == " " || $0 == "\t" })
                func points(_ n: Int) -> [SIMD3<Float>] { (0..<n).map { SIMD3(Float(w[2 + 3 * $0]) ?? 0, Float(w[3 + 3 * $0]) ?? 0, Float(w[4 + 3 * $0]) ?? 0) } }
                switch w.first {
                case "1" where w.count >= 15:
                    let v = w[2..<14].map { Float($0) ?? 0 }
                    let m = simd_float4x4(rows: [SIMD4(v[3], v[4], v[5], v[0]), SIMD4(v[6], v[7], v[8], v[1]), SIMD4(v[9], v[10], v[11], v[2]), SIMD4(0, 0, 0, 1)])
                    out.append(.file(w[14...].joined(separator: " "), Self.color(w[1]), m))
                case "2" where w.count >= 8: let p = points(2); out.append(.edge(p[0], p[1]))
                case "3" where w.count >= 11: out.append(.surface(Self.color(w[1]), points(3)))
                case "4" where w.count >= 14: out.append(.surface(Self.color(w[1]), points(4)))
                default: break
                }
            }
        }
        lock.withLock { lines[key] = out }
        return out
    }

    /// Colours given as numbers of their own count as "some other colour".
    private static func color(_ s: Substring) -> Int32 { Int32(s) ?? -1 }
}
