import BrickParts
import Foundation
import PieceFinder
import simd

setlinebuf(stdout)

/// The set the samples were made with, from `Samples/kit.txt`: a line with element number and quantity for each part.
struct Kit {
    let numbers: [String], finder: Finder

    init(_ library: PartLibrary) {
        let file = URL(fileURLWithPath: CommandLine.arguments[1]).appending(path: "../Samples/kit.txt")
        let rows = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        numbers = rows.map { $0[0] }
        finder = Finder(kit: rows.enumerated().map { ($0, $1[0], Int($1[1]) ?? 1) }, library: library)
    }
}

let usage = """
    usage: findtool <library> <command> …

      locate <sample> <element>…
          where parts lie in a picture, as the app would light them up
      whatis <sample> <x,y>…
          which parts fit best at a place
      reports <folder>
          what the search says today about everything the user reported to the app
      survey <sample>…
          how the camera stands
      colors <sample> <x,y>…
          colours relative to the table
      traits <sample> <element>…
          what speaks for and against every place, to learn the weights from
      align <folder> <name>…
          how photos lie over live pictures
      times <folder>/<name> <element>…
          how long everything takes that a user has to wait for
      poses <element>…
          the shape of a part, and how likely it lies on which side
      camera <picture>…
          how the camera stands according to the studs alone
      scene <folder> <picture>…
          saves pictures as the search sees them, in even light

    From this folder the library is ../../Library, and a sample is ../../Samples/05:room or ../../Samples/05:flash.
    CAMERA="<millimetres> <up x> <up y>" says how the camera stands if that is known already.
    """

func load(_ start: String, _ endings: [String]) -> Photo {
    for e in endings { if let p = Photo(contentsOf: URL(fileURLWithPath: start + e)) { return p } }
    print("cannot read \(start)\(endings[0])")
    exit(1)
}
func live(_ start: String) -> Photo { load(start, ["_live.jpg", "_frame1.png"]) }
func flash(_ start: String) -> Photo { load(start, ["_flash.jpg", "_flash.png"]) }

/// A recorded sample: "<folder>/<name>:flash" is its photo with flash as the live camera would have seen it, "<folder>/<name>:room" its live picture.
func sample(_ name: String) -> Photo {
    let parts = name.split(separator: ":").map(String.init), frame = live(parts[0])
    guard parts.count > 1, parts[1] == "flash" else { return frame }
    let photo = flash(parts[0])
    guard let a = PhotoMapping(photo: photo, frame: frame) else { print("photo and live picture do not match: \(name)"); exit(1) }
    return photo.warped(by: a, width: frame.width, height: frame.height)
}

let args = CommandLine.arguments
guard args.count > 2, let library = PartLibrary(folder: URL(fileURLWithPath: args[1])) else { print(usage); exit(2) }
func file(_ s: String) -> URL { URL(fileURLWithPath: s) }
func scene(_ path: String) -> TableScene {
    guard let p = Photo(contentsOf: file(path)) else { print("cannot read \(path)"); exit(1) }
    let start = Date(), s = TableScene(p)
    print(file(path).lastPathComponent, "\(p.width)×\(p.height)", String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000))
    return s
}
switch args[2] {
case "poses":
    for n in args[3...] {
        guard let e = library.element(n), let s = library.mesh(e.file).flatMap({ Shape(title: library.title(of: e.file), mesh: $0) }) else { print(n, "unknown"); continue }
        print(n, e.part, e.color, "|", s.title, "|", s.poses.map { String(format: "%.0f%%", $0.chance * 100) }.joined(separator: " "))
    }
case "scene":
    for f in args[4...] { Debug.scene(scene(f), to: file(args[3]), name: file(f).deletingPathExtension().lastPathComponent) }
case "camera":
    for f in args[3...] {
        let s = scene(f), start = Date()
        guard let c = Calibration(s) else { print("  no studs"); continue }
        print(String(format: "  %.0f mm above the table, %.2f px/mm, tilt %.1f° (%.3f %.3f), %d pairs, %.0f ms", c.camera.distance, c.camera.scale, c.camera.tilt, c.camera.up.x, c.camera.up.y, c.pairCount, Date().timeIntervalSince(start) * 1000))
    }
case "align":
    for n in args[4...] {
        let start = Date(), a = PhotoMapping(photo: flash(args[3] + "/" + n), frame: live(args[3] + "/" + n)), time = Date().timeIntervalSince(start)
        print(n, a.map { a in String(format: "%.3f [%.4f %.4f %.1f; %.4f %.4f %.1f]", a.quality, a.matrix[0][0], a.matrix[1][0], a.matrix[2][0], a.matrix[0][1], a.matrix[1][1], a.matrix[2][1]) } ?? "does not match", String(format: "%.0f ms", time * 1000))
    }
case "colors":
    let t = TableScene(sample(args[3]))
    for n in args[4...] { let q = n.split(separator: ",").map { Int($0)! }, c = t.color(around: q[0], q[1]); print(n, String(format: "%.2f %.2f %.2f", c.x, c.y, c.z)) }
case "times":
    func timed<T>(_ what: String, _ body: () -> T) -> T { let start = Date(), v = body(); print(what, String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000)); return v }
    let kit = timed("all shapes") { Kit(library) }, finder = kit.finder
    let photo = timed("read photo") { flash(args[3]) }, frame = live(args[3])
    let a = timed("line up") { PhotoMapping(photo: photo, frame: frame)! }, seen = timed("warp") { photo.warped(by: a, width: frame.width, height: frame.height) }
    let camera = TableCamera(focal: TableCamera.focal(width: seen.width, height: seen.height), center: SIMD2(Float(seen.width), Float(seen.height)) / 2, up: simd_normalize(SIMD3(-0.016, 0.009, -1)), distance: 317.8)
    let look = timed("look") { Look(seen, isFlash: true, camera: camera) }
    for n in args[4...] { if let k = kit.numbers.firstIndex(of: n) { _ = timed("find \(n)") { finder.find(k, in: look) }; _ = timed("again") { finder.find(k, in: look) } } }
    _ = timed("glance") { Glance(frame) }
case "reports":
    struct Report: Decodable { let kind: String, element: String, name: String, step: Int?, x: Float, y: Float, wasSure: Bool?, pictures: String?, camera: [Float]? }
    let kit = Kit(library), folder = args[3], lines = ((try? String(contentsOfFile: folder + "/reports.jsonl", encoding: .utf8)) ?? "").split(separator: "\n")
    var reports: [Report] = []
    for line in lines {
        guard let r = try? JSONDecoder().decode(Report.self, from: Data(line.utf8)) else { print("cannot read: \(line)"); continue }
        // Taken back right after it was made.
        if r.kind == "withdrawn" { if let i = reports.lastIndex(where: { $0.element == r.element && $0.kind != "taken" }) { reports.remove(at: i) } } else { reports.append(r) }
    }
    var looks: [String: Look] = [:], good = 0
    for r in reports {
        guard let name = r.pictures, let c = r.camera, let id = kit.numbers.firstIndex(of: r.element) else { print("no pictures: \(r.kind) \(r.element) \(r.name)"); continue }
        var found: [Finder.Find] = []
        for light in ["flash", "room"] where light == "room" || FileManager.default.fileExists(atPath: "\(folder)/\(name)_flash.jpg") {
            let key = "\(folder)/\(name):\(light)"
            if looks[key] == nil {
                let p = sample(key), camera = TableCamera(focal: TableCamera.focal(width: p.width, height: p.height), center: SIMD2(Float(p.width), Float(p.height)) / 2, up: simd_normalize(SIMD3(c[1], c[2], c[3])), distance: c[0])
                looks[key] = Look(p, isFlash: light == "flash", camera: camera)
            }
            found += kit.finder.find(id, in: looks[key]!)
        }
        let there = found.filter { simd_distance($0.middle, SIMD2(r.x, r.y)) < 30 }, says = there.contains { $0.certainty == .sure } ? "sure" : there.isEmpty ? "dark" : "maybe", isRight = r.kind == "wrong" ? says == "dark" : says == "sure"
        good += isRight ? 1 : 0
        print(isRight ? "ok   " : "WRONG", "\(r.kind): \(r.name) \(r.element) at \(Int(r.x)),\(Int(r.y)) in \(name), now \(says)")
    }
    print("\(good) of \(reports.count) as the user says")
case "traits", "locate", "whatis", "survey":
    // traits|locate <sample> <element>…, whatis <sample> <x,y>…, survey <sample>…; see `sample`.
    // CAMERA="<distance> <up x> <up y>" when it is known already.
    let kit = Kit(library), finder = kit.finder, values = (ProcessInfo.processInfo.environment["CAMERA"] ?? "").split(separator: " ").compactMap { Float($0) }
    func given(_ p: Photo) -> TableCamera? {
        values.count == 3 ? TableCamera(focal: TableCamera.focal(width: p.width, height: p.height), center: SIMD2(Float(p.width), Float(p.height)) / 2, up: simd_normalize(SIMD3(values[1], values[2], -1)), distance: values[0]) : nil
    }
    func camera(_ p: Photo, _ isFlash: Bool) -> TableCamera {
        guard let c = given(p) ?? finder.survey(p, isFlash: isFlash) else { print("cannot tell how the camera stands"); exit(1) }
        return c
    }
    if args[2] == "survey" {
        for f in args[3...] {
            let p = sample(f), start = Date(), c = finder.survey(p, isFlash: f.hasSuffix("flash"), known: given(p))
            print(f.split(separator: "/").last!, c.map { String(format: "%.1f mm above the table, tilt %.2f° (%.4f %.4f)", $0.distance, $0.tilt, $0.up.x, $0.up.y) } ?? "unknown", String(format: "%.2f s", Date().timeIntervalSince(start)))
        }
        exit(0)
    }
    let photo = sample(args[3]), isFlash = args[3].hasSuffix("flash"), look = Look(photo, isFlash: isFlash, camera: camera(photo, isFlash))
    for n in args[4...] {
        if args[2] == "whatis" {
            let q = n.split(separator: ",").map { Float($0)! }
            print(n + ": " + finder.identify(at: SIMD2(q[0], q[1]), in: look).map { f in String(format: "%.1f ", f.score) + (library.element(kit.numbers[f.id]).map { "\(library.title(of: $0.file)) #\($0.color)" } ?? "?") + " \(kit.numbers[f.id])" }.joined(separator: " | "))
            continue
        }
        guard let id = kit.numbers.firstIndex(of: n) else { continue }
        if args[2] == "traits" { Debug.traits(finder, look, id, n); continue }
        let start = Date()
        let found = finder.find(id, in: look), time = Date().timeIntervalSince(start)
        print(String(format: "TIME %@ %.2f %.2f", n, time, time))
        for f in found { print(String(format: "FIND %@ %.0f %.0f %.2f %@ %d", n, f.middle.x, f.middle.y, f.score, f.certainty == .sure ? "sure" : "maybe", f.outline.count), f.rivals.map { kit.numbers[$0] }.joined(separator: ",")) }
    }
default: print(usage)
}
