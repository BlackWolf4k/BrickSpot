import BrickParts
import CoreVideo
import Depot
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
      reports [<folder> <table>…] [-room] [-v]
          what the search says today about everything the user reported to the app
      judge <table>…
          how well the pieces are found that are known to lie on a table: 05 is a sample that is labelled in `Samples/05_pieces.txt`; what the user
          has said about the pictures of the app is read from gold/2026-12-28_213325 or reports/2026-12-28_170442
      survey <sample>…
          how the camera stands
      colors <sample> <x,y>…
          colours relative to the table
      lessons [<table>:room|flash…]
          the tables on which it is known what lies where, or everything there that speaks for and against what the search finds, for `Tools/learn.py`
      why <sample> <element,x,y>…
          how well a part fits where it is known to lie
      reasons <sample> <x,y,element[,element…]>…
          what speaks for and against each of them there, and what it could get at most
      lay <sample> <element,x,y>…
          its outline there
      everything <sample>
          the best explanation of every place, for labelling a new sample
      tones <name>…
          how the plastic of labelled pieces looks in both lights
      pace <sample> <element>…
          where the time of a search goes
      align <folder> <name>…
          how photos lie over live pictures
      times <folder>/<name> <element>…
          how long everything takes that a user has to wait for
      poses <element>…
          the shape of a part, and how likely it lies on which side
      draw <folder> <element>…
          pictures of every way a part can lie, seen from above
      camera <picture>…
          how the camera stands according to the studs alone
      scene <folder> <picture>…
          saves pictures as the search sees them, in even light

    From this folder the library is ../../Library, and a sample is ../../Samples/05:room or ../../Samples/05:flash. What the app has collected is read
    straight from where it keeps it: recordings/2026-12-28_z1:room.
    CAMERA="<millimetres> <up x> <up y>" says how the camera stands if that is known already.
    """

/// Where the app keeps what it collects.
let depot = Depot.Place(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE"] ?? CommandLine.arguments.dropFirst().first.map { $0 + "/../Config/storage.json" } ?? "")).map(Depot.init)

func stored<T: Sendable>(_ body: @escaping @Sendable (Depot) async throws -> T) -> T? {
    guard let depot else { return nil }
    nonisolated(unsafe) var out: T?
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { out = try await body(depot) } catch RemoteFolder.Problem.unreachable(let why) { print("storage: \(why)"); exit(1) } catch {}
        done.signal()
    }
    done.wait()
    return out
}
func names(on shelf: Depot.Shelf) -> [String] { stored { try await $0.files(on: shelf).map(\.name) } ?? [] }

/// Reads a file; `gold/…`, `reports/…` and `recordings/…` come from the storage, through memory only.
func read(_ path: String) -> Data? {
    let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
    guard parts.count == 2, !path.hasPrefix("/"), let shelf = Depot.Shelf(rawValue: parts[0]) else { return try? Data(contentsOf: URL(fileURLWithPath: path)) }
    return stored { try await $0.read(parts[1], on: shelf) }
}

func load(_ start: String, _ endings: [String]) -> Photo {
    for e in endings { if let p = read(start + e).flatMap(Photo.init(file:)) { return p } }
    print("cannot read \(start)\(endings[0])")
    exit(1)
}
func live(_ start: String) -> Photo { altered(load(start, ["_live.jpg", "_frame1.png"])) }
func flash(_ start: String) -> Photo { load(start, ["_flash.jpg", "_flash.png"]) }

/// The picture as it would be in other light, if LIGHT says "<red> <green> <blue> <contrast> <haze>": how much more light of each colour there
/// is, how much more light and dark differ, and how much stray light lies over everything. More light than the sensor can take is cut off.
func altered(_ p: Photo) -> Photo {
    let v = (ProcessInfo.processInfo.environment["LIGHT"] ?? "").split(separator: " ").compactMap { Float($0) }
    guard v.count == 5 else { return p }
    let gain = SIMD3(v[0], v[1], v[2]), tables = (0..<3).map { c in (0..<256).map { k -> UInt8 in
        let seen = pow(Float(k) / 255, 2.2) * gain[c] + v[4]
        return UInt8(max(0, min(255, pow(min(1, seen), v[3] / 2.2) * 255 + 0.5)))
    } }
    var out = p
    for i in out.pixels.indices { let q = out.pixels[i]; out.pixels[i] = SIMD4(tables[0][Int(q.x)], tables[1][Int(q.y)], tables[2][Int(q.z)], q.w) }
    return out
}

/// A picture as the camera hands it over.
func buffer(_ p: Photo) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, p.width, p.height, kCVPixelFormatType_32BGRA, nil, &made)
    CVPixelBufferLockBaseAddress(made!, [])
    let base = CVPixelBufferGetBaseAddress(made!)!, row = CVPixelBufferGetBytesPerRow(made!)
    for y in 0..<p.height { for x in 0..<p.width { let c = p.pixels[y * p.width + x]; (base + y * row).assumingMemoryBound(to: SIMD4<UInt8>.self)[x] = SIMD4(c.z, c.y, c.x, 255) } }
    CVPixelBufferUnlockBaseAddress(made!, [])
    return made!
}

/// Whether somebody who points at `p` means this light: inside its outline, or hardly next to it.
func isAt(_ p: SIMD2<Float>, _ outline: [SIMD2<Float>], _ middle: SIMD2<Float>) -> Bool {
    var isInside = false, near = Float.infinity, b = outline.last ?? middle
    for a in outline {
        let e = b - a, t = max(0, min(1, simd_dot(p - a, e) / max(1e-6, simd_length_squared(e))))
        near = min(near, simd_distance(p, a + e * t))
        if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isInside.toggle() }
        b = a
    }
    return isInside || near < 6
}

/// A recorded sample: "<folder>/<name>:flash" is its photo with flash as the live camera would have seen it, "<folder>/<name>:room" its live picture.
func sample(_ name: String) -> Photo {
    let parts = name.split(separator: ":").map(String.init), frame = live(parts[0])
    guard parts.count > 1, parts[1] == "flash" else { return frame }
    let photo = flash(parts[0])
    // What the app has kept is laid over the live picture already.
    if [Depot.Shelf.gold, .reports].contains(where: { parts[0].hasPrefix($0.rawValue + "/") }) { return photo }
    guard let a = PhotoMapping(photo: photo, frame: frame) else { print("photo and live picture do not match: \(name)"); exit(1) }
    return photo.warped(by: a, width: frame.width, height: frame.height)
}

/// The table as the app sees it: with flash, the live picture helps out.
func look(_ name: String, _ camera: TableCamera, _ finder: Finder) -> Look {
    func light(_ p: Photo, _ isFlash: Bool) -> TableLight { isTuned ? finder.light(in: p, isFlash: isFlash) : TableLight() }
    let isFlash = name.hasSuffix(":flash"), p = sample(name)
    guard isFlash else { return Look(p, isFlash: false, camera: camera, light: light(p, false)) }
    let r = live(String(name.dropLast(6)))
    return Look(p, isFlash: true, camera: camera, room: Look(r, isFlash: false, camera: camera, light: light(r, false)), light: light(p, true))
}
/// Whether to measure the light, as the app does; PLAIN=1 takes it as it is.
let isTuned = ProcessInfo.processInfo.environment["PLAIN"] == nil

let args = CommandLine.arguments
guard args.count > 2, let library = PartLibrary(folder: URL(fileURLWithPath: args[1])) else { print(usage); exit(2) }
func file(_ s: String) -> URL { URL(fileURLWithPath: s) }
func scene(_ path: String) -> TableScene {
    guard let p = Photo(contentsOf: file(path)) else { print("cannot read \(path)"); exit(1) }
    let start = Date(), s = TableScene(p)
    print(file(path).lastPathComponent, "\(p.width)×\(p.height)", String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000))
    return s
}
/// The parts that are likely to lie on the table: BAG names a file with their element numbers.
func expected(_ kit: Kit) -> Set<Int>? {
    guard let path = ProcessInfo.processInfo.environment["BAG"], let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    let numbers = Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    return Set(kit.numbers.indices.filter { numbers.contains(kit.numbers[$0]) })
}

switch args[2] {
case "poses":
    for n in args[3...] {
        guard let e = library.element(n), let s = library.mesh(e.file).flatMap({ Shape(title: library.title(of: e.file), mesh: $0) }) else { print(n, "unknown"); continue }
        print(n, e.part, e.color, "|", s.title, "|", s.poses.map { String(format: "%.0f%%", $0.chance * 100) }.joined(separator: " "))
    }
case "draw":
    // Every way a part can lie, seen from above.
    for n in args[4...] {
        guard let e = library.element(n), let s = library.mesh(e.file).flatMap({ Shape(title: library.title(of: e.file), mesh: $0) }) else { print(n, "unknown"); continue }
        Debug.shape(s, scale: 9, to: file(args[3]).appending(path: n + ".png"))
        print(n, s.title, s.poses.map { String(format: "%.0f%%", $0.chance * 100) }.joined(separator: " "))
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
    let camera = TableCamera(focal: TableCamera.focal(width: seen.width, height: seen.height), center: SIMD2(Float(seen.width), Float(seen.height)) / 2, up: simd_normalize(SIMD3(-0.0216, 0.0013, -1)), distance: 310)
    let room = timed("look") { Look(frame, isFlash: false, camera: camera) }, look = timed("with flash") { Look(seen, isFlash: true, camera: camera, room: room) }
    for n in args[4...] { if let k = kit.numbers.firstIndex(of: n) { _ = timed("find \(n)") { finder.find(k, in: look) }; _ = timed("again") { finder.find(k, in: look) } } }
    _ = timed("glance") { Glance(frame) }
case "reports":
    let kit = Kit(library), folder = args.count > 3 ? args[3] : "reports"
    let wanted = args.dropFirst(4).filter { !$0.hasPrefix("-") }.map { $0.split(separator: "=").map(String.init) }, isLoud = args.contains("-v")
    var reports = Report.all(in: folder)
    if !wanted.isEmpty {
        reports = reports.compactMap { r in
            guard let table = wanted.first(where: { $0.contains(r.pictures ?? "") }) else { return nil }
            var r = r
            r.pictures = table[0]
            return r
        }
    }
    struct Table { let look: Look, size: SIMD2<Float> }
    func table(_ name: String, _ c: [Float]) -> Table {
        let file = "\(folder)/\(name)", hasFlash = !args.contains("-room") && read(file + "_flash.jpg") != nil, best = file + (hasFlash ? ":flash" : ":room"), p = sample(best), size = SIMD2(Float(p.width), Float(p.height))
        let then = TableCamera(focal: TableCamera.focal(width: p.width, height: p.height), center: size / 2, up: simd_normalize(SIMD3(c[1], c[2], c[3])), distance: c[0])
        // It has learned to measure better since.
        let camera = kit.finder.survey(p, isFlash: hasFlash, known: then)?.camera ?? then
        print(String(format: "%@ camera %.1f mm (%.4f %.4f), at the time %.1f mm (%.4f %.4f)", name, camera.distance, camera.up.x, camera.up.y, then.distance, then.up.x, then.up.y))
        return Table(look: look(best, camera, kit.finder), size: size)
    }
    func isOn(_ r: Report, _ l: Place, _ t: Table) -> Bool { isAt(SIMD2(r.x, r.y), l.outline.map { $0 * t.size }, l.middle * t.size) }
    var tables: [String: Table] = [:], found: [String: [Place]] = [:], lit: [String: [Place]] = [:], good = 0
    for r in reports {
        guard let name = r.pictures, let c = r.camera, let id = kit.numbers.firstIndex(of: r.element) else { print("no pictures: \(r.kind) \(r.element) \(r.name)"); continue }
        let t = tables[name] ?? table(name, c), key = "\(name) \(r.element)"
        tables[name] = t
        // As in the app: the best picture decides, and only what is worth it is shown.
        if lit[key] == nil {
            found[key] = kit.finder.find(id, in: t.look).map { Place($0, in: t.size) }
            lit[key] = found[key]!.worthShowing
        }
        let there = lit[key]!.filter { isOn(r, $0, t) }, says = there.contains(where: \.isSure) ? "sure" : there.isEmpty ? "dark" : "maybe", isRight = r.kind == "wrong" ? says == "dark" : says == "sure"
        good += isRight ? 1 : 0
        print(isRight ? "ok   " : "WRONG", "\(r.kind): \(r.name) \(r.element) at \(Int(r.x)),\(Int(r.y)) in \(name), now \(says)")
        if isLoud { for f in found[key]!.filter({ isOn(r, $0, t) }).prefix(2) { print(String(format: "        match %.3f chance %.2f", f.match, f.chance), "rivals", f.rivals.map { kit.numbers[$0] }) } }
    }
    print("\(good) of \(reports.count) as the user says")
    for (name, t) in tables.sorted(by: { $0.key < $1.key }) {
        // The same piece may have been pointed out more than once.
        var pieces: [Report] = [], count = (solid: 0, dashed: 0, dark: 0, wrong: 0)
        for r in reports where r.pictures == name && r.kind != "wrong" && !pieces.contains(where: { $0.element == r.element && simd_distance(SIMD2($0.x, $0.y), SIMD2(r.x, r.y)) < 25 }) {
            pieces.append(r)
            let on = lit["\(name) \(r.element)"]?.filter { isOn(r, $0, t) } ?? []
            if on.contains(where: \.isSure) { count.solid += 1 } else if on.isEmpty { count.dark += 1 } else { count.dashed += 1 }
        }
        for (key, lights) in lit where key.hasPrefix(name) {
            count.wrong += lights.count { l in let on = pieces.filter { isOn($0, l, t) }; return !on.isEmpty && !on.contains { key.hasSuffix($0.element) } }
        }
        print("\(name) of \(pieces.count) pieces: solid \(count.solid), dashed \(count.dashed), dark \(count.dark); lights on something else: \(count.wrong)")
    }
case "judge":
    // Every kind of part that is known to lie on a table is searched as the app does it, and some that are not there.
    struct Tally { var parts = 0, first = 0, dark = 0, lit = (sure: 0, maybe: 0, not: 0), sure = (right: 0, wrong: 0), maybe = (right: 0, wrong: 0), absent = (count: 0, sure: 0, maybe: 0) }
    let kit = Kit(library), finder = kit.finder, isLoud = args.contains("-v")
    for name in args[3...] where !name.hasPrefix("-") {
        let path = name.contains("/") ? name : "../../Samples/" + name, start = Date()
        guard let table = KnownTable(path) else { print("\(name): nothing is known about it"); continue }
        let hasFlash = read(path + "_flash.jpg") != nil, lights = args.contains("-room") || !hasFlash ? ["room"] : ["room", "flash"], frame = sample(path + ":room"), size = SIMD2(Float(frame.width), Float(frame.height))
        // What the app has kept is judged as the app saw it.
        guard let camera = table.position(for: frame) ?? finder.survey(sample(path + (hasFlash ? ":flash" : ":room")), isFlash: hasFlash)?.camera else { print("\(name): no studs"); continue }
        let looks = Dictionary(uniqueKeysWithValues: lights.map { ($0, look("\(path):\($0)", camera, finder)) }), places = table.pieces
        let there = (places + table.wrong).reduce(into: table.reviewed ?? []) { $0.formUnion($1.elements) }, known = kit.numbers.indices.filter { finder.parts[$0].isKnown }
        // Where everything is known, so are the parts that do not lie there. If the bag is known, only its parts are asked for, as in the app.
        let absent = table.reviewed == nil ? known.filter { !there.contains(kit.numbers[$0]) } : [], bag = expected(kit)
        let wanted = bag.map { b in known.filter { b.contains($0) } } ?? known.filter { there.contains(kit.numbers[$0]) } + stride(from: 0, to: absent.count, by: 4).map { absent[$0] }
        var tallies: [String: Tally] = [:], flashes = 0
        for id in wanted {
            let n = kit.numbers[id], here = places.filter { $0.elements.contains(n) }, isFlexible = finder.parts[id].isFlexible
            func isOn(_ p: KnownTable.Piece, _ l: Place) -> Bool { KnownTable.isOn(p, l.outline.map { $0 * size }, l.middle * size, isFlexible: isFlexible) }
            func isRight(_ l: Place) -> Bool { here.contains { isOn($0, l) } }
            /// Whether nobody has said what lies there.
            func isOpen(_ l: Place, _ light: String) -> Bool { if case .open = table.verdict(n, isFlexible: isFlexible, l.outline.map { $0 * size }, l.middle * size, isFlash: light != "room", in: size) { true } else { false } }
            func count(_ f: [Place], _ light: String) {
                var t = tallies[light, default: Tally()]
                if here.isEmpty { t.absent.count += 1; t.absent.sure += f.contains(where: \.isSure) ? 1 : 0; t.absent.maybe += f.contains { !$0.isSure } ? 1 : 0 } else {
                    t.parts += 1
                    if f.isEmpty { t.dark += 1 } else if isRight(f[0]) { t.first += 1 }
                }
                for h in here { if f.contains(where: { $0.isSure && isOn(h, $0) }) { t.lit.sure += 1 } else if f.contains(where: { isOn(h, $0) }) { t.lit.maybe += 1 } else { t.lit.not += 1 } }
                for x in f {
                    let ok = isRight(x)
                    if x.isSure { if ok { t.sure.right += 1 } else { t.sure.wrong += 1 } } else { if ok { t.maybe.right += 1 } else { t.maybe.wrong += 1 } }
                    if isLoud, !ok, x.isSure || !here.isEmpty {
                        let m = x.middle * size, near = (places + table.wrong).min { simd_distance($0.at, m) < simd_distance($1.at, m) }!
                        print(String(format: "    %@ %@ %@ %@ at %.0f,%.0f chance %.2f, %.0f px from %@", light, x.isSure ? "SURE " : "maybe", n, library.element(n).map { library.title(of: $0.file) } ?? "?", m.x, m.y, x.chance, simd_distance(near.at, m), near.elements.sorted().joined(separator: ",")))
                    }
                }
                if isLoud, !here.isEmpty, !f.contains(where: isRight) { print("    \(light) nothing right for \(n) \(library.element(n).map { library.title(of: $0.file) } ?? "?") at \(here.map { "\(Int($0.at.x)),\(Int($0.at.y))" }.joined(separator: " "))") }
                tallies[light] = t
            }
            for light in lights {
                let found = finder.find(id, in: looks[light]!, expected: expected(kit)).map { Place($0, in: size) }.filter { isRight($0) || !isOpen($0, light) }
                count(found, light)
                if light == "room", !here.isEmpty, !found.contains(where: \.isSure) { flashes += 1 }
                // As in the app: the best picture decides, and only what is worth it is shown.
                if light == lights.last { count(found.worthShowing, "app") }
            }
        }
        for light in lights + ["app"] {
            let t = tallies[light]!
            print(String(format: "%@ %@ first light right %d of %d (%d dark) | pieces lit: solid %d dashed %d dark %d | sure %d right %d wrong | maybe %d right %d wrong | absent parts: %d, sure of %d, doubtful %d", name, light.padding(toLength: 5, withPad: " ", startingAt: 0),
                t.first, t.parts, t.dark, t.lit.sure, t.lit.maybe, t.lit.not, t.sure.right, t.sure.wrong, t.maybe.right, t.maybe.wrong, t.absent.count, t.absent.sure, t.absent.maybe))
        }
        print(String(format: "%@ camera %.1f mm (%.4f %.4f), %d parts needed the flash, %.0f s", name, camera.distance, camera.up.x, camera.up.y, flashes, Date().timeIntervalSince(start)))
    }
case "shine":
    // shine <picture> <element>…: what the app would light up for these parts, with outlines: from room light, or from the flash if that leaves nothing
    // sure; everything from both with BOTH=1. CAMERA="<distance> <up x> <up y>" is needed.
    let kit = Kit(library), finder = kit.finder, name = args[3], env = ProcessInfo.processInfo.environment, given = (env["CAMERA"] ?? "").split(separator: " ").compactMap { Float($0) }
    guard given.count == 3 else { print("no camera given"); exit(1) }
    let live = sample(name + ":room"), camera = TableCamera(focal: TableCamera.focal(width: live.width, height: live.height), center: SIMD2(Float(live.width), Float(live.height)) / 2, up: simd_normalize(SIMD3(given[1], given[2], -1)), distance: given[0])
    let lit = sample(name + ":flash"), room = Look(live, isFlash: false, camera: camera, light: finder.light(in: live, isFlash: false)), flash = Look(lit, isFlash: true, camera: camera, room: room, light: finder.light(in: lit, isFlash: true))
    for n in args[4...] {
        guard let id = kit.numbers.firstIndex(of: n) else { print("UNKNOWN", n); continue }
        func shown(_ l: Look) -> [Finder.Find] { let all = finder.find(id, in: l, expected: expected(kit)), s = all.map { Place($0, in: SIMD2(1, 1)) }.worthShowing; return all.filter { f in s.contains { $0.middle == f.middle } } }
        func tell(_ found: [Finder.Find], _ light: String) {
            for f in found { print("LIGHT", n, light, f.certainty, String(format: "%.0f %.0f %.3f %.3f |", f.middle.x, f.middle.y, f.match, f.chance), f.outline.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " ")) }
        }
        let first = shown(room), isEnough = first.contains { $0.certainty == .sure }
        print("PART", n, isEnough ? "room" : "flash")
        if isEnough || env["BOTH"] != nil { tell(first, "room") }
        if !isEnough || env["BOTH"] != nil { tell(shown(flash), "flash") }
    }
case "all":
    // Everything that would light up in a picture nobody has labelled, for every part of the set.
    let kit = Kit(library), finder = kit.finder
    for name in args[3...] {
        let isFlash = name.hasSuffix("flash"), start = Date()
        guard let camera = finder.survey(sample(name), isFlash: isFlash)?.camera else { print("\(name): no studs"); continue }
        let l = look(name, camera, finder)
        var kinds = 0, lights: [(part: Int, find: Finder.Find)] = []
        for p in finder.parts where p.isKnown {
            let found = finder.find(p.id, in: l), shown = found.map { Place($0, in: SIMD2(1, 1)) }.worthShowing, lit = found.filter { f in shown.contains { $0.middle == f.middle } }
            kinds += lit.contains { $0.certainty == .sure } ? 1 : 0
            lights += lit.map { (p.id, $0) }
        }
        let sure = lights.count { $0.find.certainty == .sure }
        print("\(name.split(separator: "/").last!) \(String(format: "%.0f mm, %.1f°", camera.distance, camera.tilt)): \(kinds) kinds for sure, \(sure) sure lights, \(lights.count - sure) doubtful ones, \(Int(Date().timeIntervalSince(start))) s")
        for (part, f) in lights.sorted(by: { $0.find.middle.x < $1.find.middle.x }) {
            let n = kit.numbers[part]
            print(f.certainty == .sure ? "SURE " : "maybe", n, library.element(n).map { library.title(of: $0.file) } ?? "?", "at \(Int(f.middle.x)),\(Int(f.middle.y))", String(format: "match %.2f chance %.2f", f.match, f.chance), "|", f.outline.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))
        }
    }
case "light":
    // How the light falls in a picture, compared with the light the colours were measured in.
    let finder = Kit(library).finder
    for f in args[3...] {
        let p = sample(f), start = Date(), l = finder.light(in: p, isFlash: f.hasSuffix("flash"))
        print(f.split(separator: "/").last!, String(format: "level %+.2f (red %+.2f, blue %+.2f), contrast %.2f, haze %+.3f (red %+.3f, blue %+.3f), %.0f ms", l.level, l.tint.x, l.tint.y, l.contrast, l.haze, l.hazeTint.x, l.hazeTint.y, Date().timeIntervalSince(start) * 1000))
        let areas = finder.areas(in: p, isFlash: f.hasSuffix("flash"))
        if ProcessInfo.processInfo.environment["EACH"] != nil { for a in areas.sorted(by: { $0.color.y < $1.color.y }) { print(String(format: "    %4d px  %.2f %.2f %.2f  %d", a.size, a.color.x, a.color.y, a.color.z, a.best)) } }
        print("  \(areas.count) areas:", Dictionary(grouping: areas, by: \.best).sorted { $0.value.count > $1.value.count }.map { c, a in
            func middle(_ k: Int) -> Float { a.map { $0.color[k] }.sorted()[a.count / 2] }
            return String(format: "%d ×%d (%.2f %.2f %.2f)", c, a.count, middle(0), middle(1), middle(2))
        }.joined(separator: ", "))
    }
case "meter":
    // How quickly the live measurement follows a change of the light, tick by tick: first as it is, then with LIGHT, then as it was.
    let finder = Kit(library).finder, plain = load(args[3], ["_live.jpg", "_frame1.png"]), other = altered(plain)
    var meter = LightMeter()
    for (name, p) in [("as it is", plain), ("changed", other), ("as it was", plain)] {
        let frame = buffer(p), whole = finder.light(in: p, isFlash: false)
        print(name, String(format: "the whole picture says level %+.2f, contrast %.2f, haze %+.3f", whole.level, whole.contrast, whole.haze))
        for tick in 1...10 {
            let start = Date()
            meter = finder.follow(meter, frame)
            print(String(format: "   %2d  level %+.2f, contrast %.2f, haze %+.3f, %.0f ms", tick, meter.light.level, meter.light.contrast, meter.light.haze, Date().timeIntervalSince(start) * 1000))
        }
    }
case "tones":
    // For learning how colours look: "TONE <sample> <colour> <element> <x> <y> <level?> <miss> <r,g,b with flash>,<r,g,b in room light> …" with a
    // sample of the pixels of each labelled piece.
    let kit = Kit(library), finder = kit.finder
    for name in args[3...] {
        let folder = "../../Samples/" + name
        guard let camera = finder.survey(sample(folder + ":flash"), isFlash: true)?.camera else { continue }
        let flash = Look(sample(folder + ":flash"), isFlash: true, camera: camera), room = look(folder + ":room", camera, finder)
        for line in ((try? String(contentsOfFile: folder + "_pieces.txt", encoding: .utf8)) ?? "").split(separator: "\n") {
            let w = line.split(separator: " ").map(String.init), at = SIMD2(Float(w[0])!, Float(w[1])!), n = String(w[2].split(separator: ",")[0])
            guard !w[2].contains("?"), let id = kit.numbers.firstIndex(of: n), let p = finder.pixels(of: id, at: at, in: flash, room), let e = library.element(n) else { continue }
            for (isLevel, all) in [(1, p.level), (0, p.other)] where all.count > 20 {
                print("TONE", name, e.color, n, Int(at.x), Int(at.y), isLevel, String(format: "%.2f", p.miss), stride(from: 0, to: all.count, by: max(1, all.count / 80)).map { k in
                    let (a, b) = all[k]
                    return String(format: "%.3f,%.3f,%.3f,%.3f,%.3f,%.3f", a.x, a.y, a.z, b.x, b.y, b.z)
                }.joined(separator: " "))
            }
        }
    }
case "everything":
    // For labelling: "PIECE x y | element score, … | outline".
    let kit = Kit(library), p = sample(args[3]), isFlash = args[3].hasSuffix("flash")
    guard let camera = kit.finder.survey(p, isFlash: isFlash)?.camera else { print("no studs"); exit(1) }
    for (f, o) in kit.finder.everything(in: look(args[3], camera, kit.finder)) {
        print("PIECE", Int(f.middle.x), Int(f.middle.y), "|", o.prefix(8).map { "\(kit.numbers[$0.id]) \(String(format: "%.1f", $0.score))" }.joined(separator: ","), "|", f.outline.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))
    }
case "examine":
    let finder = Kit(library).finder
    for f in args[3...] { print(f.split(separator: "/").last!); finder.examine(sample(f), isFlash: f.hasSuffix("flash")) }
case "lessons":
    // lessons: all tables on which it is known what lies where; lessons <table>:<light>…: everything that speaks for and against what the search
    // finds there, and whether it is right. `Tools/learn.py` learns from that.
    if args.count < 4 { print(KnownTable.all().joined(separator: "\n")); exit(0) }
    let kit = Kit(library), finder = kit.finder
    for name in args[3...] {
        let isFlash = name.hasSuffix(":flash"), start = name.split(separator: ":")[0]
        guard let t = KnownTable(String(start)) else { print("nothing is known about \(name)"); exit(1) }
        let photo = sample(name), size = SIMD2(Float(photo.width), Float(photo.height))
        let then = t.position(for: photo)
        // The flash shows best how the camera stands.
        guard let camera = (then == nil && !isFlash ? finder.survey(sample(start + ":flash"), isFlash: true)?.camera : finder.survey(photo, isFlash: isFlash, known: then)?.camera) ?? then else { print("cannot tell how the camera stands"); exit(1) }
        let look = look(name, camera, finder), there = Set(t.pieces.flatMap(\.elements)), rest = kit.numbers.filter { !there.contains($0) }
        // Where everything is known, parts that are not there teach something as well.
        let wanted = t.reviewed.map { r in kit.numbers.filter { n in there.contains(n) || r.contains(n) || t.wrong.contains { $0.elements.contains(n) } } } ?? kit.numbers.filter(there.contains) + stride(from: 0, to: rest.count, by: 3).map { rest[$0] }
        print("TABLE", name)
        for (k, p) in t.pieces.enumerated() { print("PIECE", k, p.isGold ? "gold" : "-", Int(p.at.x), Int(p.at.y), p.elements.sorted().joined(separator: ",")) }
        for n in wanted {
            let id = kit.numbers.firstIndex(of: n)!
            for set in Debug.candidates(finder, look, id) {
                let said = set.map { t.verdict(kit.numbers[$0.part], isFlexible: finder.parts[$0.part].isFlexible, $0.outline, $0.middle, isFlash: isFlash, in: size) }
                // Something has to be known: what lies there, or at least that this part does not.
                let right = said.compactMap { if case .there(let k) = $0 { k } else { nil } }.first
                var isGold = right.map { t.pieces[$0].isGold } ?? false
                if right == nil { if case .not(let g) = said[0] { isGold = g } else { continue } }
                for (i, c) in set.enumerated() {
                    let p = finder.parts[c.part], mark = switch said[i] { case .there(let k): "+\(k)"; case .not: "-"; case .open: "?" }
                    print(i == 0 ? "FOUND" : "RIVAL", mark, isGold ? "gold" : "-", kit.numbers[c.part], p.isClear ? 1 : 0, p.quantity, String(format: "%.0f %.0f %.1f %.1f %.3f", c.middle.x, c.middle.y, c.tilt, c.rise, c.chance), c.traits.map { String(format: "%.2f", $0) }.joined(separator: " "))
                }
            }
        }
    }
case "places", "why", "lay", "pace", "locate", "whatis", "survey", "reasons":
    // locate <sample> <element>…, whatis <sample> <x,y>…, survey <sample>…; see `sample`.
    // CAMERA="<distance> <up x> <up y>" when it is known already, or for `survey` what it is believed to be. BAG=<file> as for `shine`.
    let kit = Kit(library), finder = kit.finder, values = (ProcessInfo.processInfo.environment["CAMERA"] ?? "").split(separator: " ").compactMap { Float($0) }
    func given(_ p: Photo) -> TableCamera? {
        values.count == 3 ? TableCamera(focal: TableCamera.focal(width: p.width, height: p.height), center: SIMD2(Float(p.width), Float(p.height)) / 2, up: simd_normalize(SIMD3(values[1], values[2], -1)), distance: values[0]) : nil
    }
    func camera(_ p: Photo, _ isFlash: Bool) -> TableCamera {
        guard let c = given(p) ?? finder.survey(p, isFlash: isFlash)?.camera else { print("cannot tell how the camera stands"); exit(1) }
        return c
    }
    if args[2] == "survey" {
        for f in args[3...] {
            let p = sample(f), start = Date(), c = finder.survey(p, isFlash: f.hasSuffix("flash"), known: given(p), expected: expected(kit))
            print(f.split(separator: "/").last!, c.map { String(format: "%.1f mm above the table, tilt %.2f° (%.4f %.4f)", $0.camera.distance, $0.camera.tilt, $0.camera.up.x, $0.camera.up.y) + ($0.isSure ? "" : ", not sure") } ?? "unknown", String(format: "%.2f s", Date().timeIntervalSince(start)))
        }
        exit(0)
    }
    let photo = sample(args[3]), isFlash = args[3].hasSuffix("flash"), look = look(args[3], camera(photo, isFlash), finder)
    for n in args[4...] {
        if args[2] == "whatis" {
            let q = n.split(separator: ",").map { Float($0)! }
            print(n + ": " + finder.identify(at: SIMD2(q[0], q[1]), in: look).map { f in String(format: "%.1f ", f.score) + (library.element(kit.numbers[f.id]).map { "\(library.title(of: $0.file)) #\($0.color)" } ?? "?") + " \(kit.numbers[f.id])" }.joined(separator: " | "))
            continue
        }
        if args[2] == "lay" {
            // <element>,<x>,<y>: the same line as `everything` for one part that is known to lie there.
            let w = n.split(separator: ",").map(String.init)
            if w.count == 3, let id = kit.numbers.firstIndex(of: w[0]), let f = finder.find(id, at: SIMD2(Float(w[1])!, Float(w[2])!), in: look) {
                print("PIECE", Int(f.middle.x), Int(f.middle.y), "|", "\(w[0]) \(String(format: "%.1f", f.score))", "|", f.outline.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" }.joined(separator: " "))
            }
            continue
        }
        if args[2] == "reasons" {
            let w = n.split(separator: ",").map(String.init)
            guard w.count > 2, let x = Float(w[0]), let y = Float(w[1]) else { print(usage); exit(1) }
            print("\(args[3].suffix(5)) at \(w[0]),\(w[1])")
            Debug.reasons(finder, look, w[2...].compactMap { e in kit.numbers.firstIndex(of: e).map { ($0, e) } }, at: SIMD2(x, y))
            continue
        }
        if args[2] == "why" {
            // <element>,<x>,<y>
            let w = n.split(separator: ",").map(String.init)
            if w.count == 3, let id = kit.numbers.firstIndex(of: w[0]) { Debug.why(finder, look, id, w[0], at: SIMD2(Float(w[1])!, Float(w[2])!)) }
            continue
        }
        guard let id = kit.numbers.firstIndex(of: n) else { continue }
        if args[2] == "pace" { Debug.pace(finder, look, id); continue }
        if args[2] == "places" { Debug.places(finder, look, id, n); continue }
        let start = Date()
        let found = finder.find(id, in: look), time = Date().timeIntervalSince(start)
        print(String(format: "TIME %@ %.2f %.2f", n, time, time))
        for f in found { print(String(format: "FIND %@ %.0f %.0f %.2f %@ %d", n, f.middle.x, f.middle.y, f.chance, f.certainty == .sure ? "sure" : "maybe", f.outline.count), f.rivals.map { kit.numbers[$0] }.joined(separator: ",")) }
    }
default: print(usage)
}
