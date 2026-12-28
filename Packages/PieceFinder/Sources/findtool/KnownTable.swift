import Depot
import Foundation
import PieceFinder
import simd

/// A table on which somebody has said what lies where. The search learns from these how much everything counts.
@MainActor struct KnownTable {
    struct Piece {
        let at: SIMD2<Float>, elements: Set<String>
        /// Said about a table that the user has gone through and saved.
        var isGold = false
    }

    /// What is known about a part at a place: it is one of the known pieces, it does not lie there, or nobody has said anything about it.
    enum Verdict {
        case there(Int), not(isGold: Bool), open
    }

    /// As for `sample`, for example "../../Samples/05" or "gold/2026-12-28_213312".
    let name: String
    var pieces: [Piece] = []
    /// What does not lie where the search had lit it up.
    var wrong: [Piece] = []
    /// Places where nobody can tell what lies there.
    var unclear: [SIMD2<Float>] = []
    /// The parts that lie nowhere but where the table says so. Nothing means all parts of the set.
    var reviewed: Set<String>? = []
    /// How the camera stood, if that is known.
    var camera: [Float]?

    func position(for photo: Photo) -> TableCamera? {
        let size = SIMD2(Float(photo.width), Float(photo.height))
        return camera.map { TableCamera(focal: TableCamera.focal(width: photo.width, height: photo.height), center: size / 2, up: simd_normalize(SIMD3($0[1], $0[2], $0[3])), distance: $0[0]) }
    }
    /// The cells of a `Glance` where the photo with flash shows something else than the live picture.
    var changed: Set<Int> = []

    /// Whether something with this outline covers a piece. Cables are so long that any point on them will do.
    static func isOn(_ p: Piece, _ outline: [SIMD2<Float>], _ middle: SIMD2<Float>, isFlexible: Bool) -> Bool { isAt(p.at, outline, middle) || isFlexible && outline.contains { simd_distance($0, p.at) < 40 } }

    func verdict(_ number: String, isFlexible: Bool, _ outline: [SIMD2<Float>], _ middle: SIMD2<Float>, isFlash: Bool, in size: SIMD2<Float>) -> Verdict {
        func isOn(_ p: Piece) -> Bool { Self.isOn(p, outline, middle, isFlexible: isFlexible) }
        if isFlash, !changed.isEmpty {
            let cell = SIMD2<Int>(middle / size * SIMD2(Float(Glance.columns), Float(Glance.rows)))
            for y in cell.y - 1...cell.y + 1 { for x in cell.x - 1...cell.x + 1 where (0..<Glance.columns).contains(x) && changed.contains(y * Glance.columns + x) { return .open } }
        }
        let on = pieces.indices.filter { isOn(pieces[$0]) }
        if let k = on.first(where: { pieces[$0].elements.contains(number) }) { return .there(k) }
        if unclear.contains(where: { simd_distance($0, middle) < 45 }) { return .open }
        if let k = on.first { return .not(isGold: pieces[k].isGold) }
        if let w = wrong.first(where: { $0.elements.contains(number) && isOn($0) }) { return .not(isGold: w.isGold) }
        return reviewed?.contains(number) ?? true ? .not(isGold: false) : .open
    }

    // MARK: Where they come from

    /// A labelled sample, one that the user has saved, or single reports about the pictures of that name.
    init?(_ name: String) {
        self.name = name
        if name.hasPrefix(Depot.Shelf.gold.rawValue + "/") {
            guard let t = read(name + ".json").flatMap({ try? CheckedTable(from: $0) }) else { return nil }
            for p in t.pieces { for m in p.marks {
                let piece = Piece(at: SIMD2(Float(m.x), Float(m.y)), elements: [p.element], isGold: true)
                if m.kind.isThere { pieces.append(piece) } else { wrong.append(piece) }
            } }
            reviewed = Set(t.pieces.map(\.element))
            camera = t.camera
            changed = Set(t.changedSinceFlash ?? [])
        } else if name.hasPrefix(Depot.Shelf.reports.rawValue + "/") {
            for r in Report.all() where "\(Depot.Shelf.reports.rawValue)/\(r.pictures ?? "")" == name {
                let piece = Piece(at: SIMD2(r.x, r.y), elements: [r.element])
                if r.kind == "wrong" { wrong.append(piece) } else if !pieces.contains(where: { $0.elements == piece.elements && simd_distance($0.at, piece.at) < 25 }) { pieces.append(piece) }
                camera = r.camera
            }
        } else {
            for line in String(decoding: read(name + "_pieces.txt") ?? Data(), as: UTF8.self).split(separator: "\n") {
                let w = line.split(separator: " ")
                guard w.count == 3, let x = Float(w[0]), let y = Float(w[1]) else { continue }
                let p = Piece(at: SIMD2(x, y), elements: Set(w[2].split(separator: ",").map(String.init)))
                if p.elements.contains("?") { unclear.append(p.at) } else { pieces.append(p) }
            }
            reviewed = nil
        }
        if pieces.isEmpty, wrong.isEmpty { return nil }
    }

    /// All there are, each with the lights in which there is a picture of it. What the user has saved takes the place of single reports about the same pictures.
    static func all() -> [String] {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appending(path: "../Samples").standardizedFileURL
        let samples = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix("_pieces.txt") }.sorted().map { "\(folder.path)/\($0.dropLast(11))" }
        let gold = names(on: .gold), reports = names(on: .reports), saved = gold.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        var said: [String] = []
        for r in Report.all() { if let p = r.pictures, !said.contains(p), !saved.contains(p) { said.append(p) } }
        func both(_ names: [String], _ shelf: Depot.Shelf, _ files: [String]) -> [String] {
            names.flatMap { n in ["live", "flash"].filter { files.contains("\(n)_\($0).jpg") }.map { "\(shelf.rawValue)/\(n):\($0 == "live" ? "room" : "flash")" } }
        }
        return samples.flatMap { [$0 + ":room", $0 + ":flash"] } + both(said, .reports, reports) + both(saved, .gold, gold)
    }
}

/// What the user has said about a single light or brick.
struct Report: Decodable {
    let kind: String, element: String, name: String, step: Int?, x: Float, y: Float, wasSure: Bool?
    var pictures: String?
    let camera: [Float]?

    /// Everything that still holds.
    @MainActor static func all(in folder: String = Depot.Shelf.reports.rawValue) -> [Report] {
        var out: [Report] = []
        for line in String(decoding: read(folder + "/reports.jsonl") ?? Data(), as: UTF8.self).split(separator: "\n") {
            guard let r = try? JSONDecoder().decode(Report.self, from: Data(line.utf8)) else { print("cannot read: \(line)"); continue }
            // Somebody only looked at the piece.
            if r.kind == "moved" { continue }
            // Taken back right after it was made.
            if r.kind == "withdrawn" { if let i = out.lastIndex(where: { $0.element == r.element && $0.kind != "taken" }) { out.remove(at: i) } } else { out.append(r) }
        }
        return out
    }
}
