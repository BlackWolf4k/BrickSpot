import BrickParts
import Foundation
import Testing
import simd
@testable import PieceFinder

private let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL

/// Runs on pictures of real bricks that were taken with an iPhone 14, when they and the part library lie in the project.
@Suite(.serialized, .enabled(if: ["Samples/kit.txt", "Library/LDraw/complete.zip"].allSatisfy { FileManager.default.fileExists(atPath: project.appending(path: $0).path) })) struct SampleTests {
    /// Element numbers of the set the bricks are from, and a finder for them.
    static let kit: (numbers: [String], finder: Finder)? = {
        guard let library = PartLibrary(folder: project.appending(path: "Library")), let text = try? String(contentsOf: project.appending(path: "Samples/kit.txt"), encoding: .utf8) else { return nil }
        let rows = text.split(separator: "\n").map { $0.split(separator: " ") }
        return (rows.map { String($0[0]) }, Finder(kit: rows.enumerated().map { (id: $0, number: String($1[0]), quantity: Int($1[1]) ?? 1) }, library: library))
    }()

    /// The live picture, and the photo with flash laid over it.
    private func pictures(_ name: String) throws -> (live: Photo, flash: Photo, mapping: PhotoMapping) {
        func file(_ ending: String) throws -> Photo { try #require(Photo(contentsOf: project.appending(path: "Samples/\(name)_\(ending).jpg"))) }
        let live = try file("live"), flash = try file("flash"), mapping = try #require(PhotoMapping(photo: flash, frame: live))
        return (live, flash.warped(by: mapping, width: live.width, height: live.height), mapping)
    }

    /// What lies where: a line with x, y and the element numbers that look like it for each piece, or a question mark if nobody could tell.
    private func places(_ name: String) throws -> [(at: SIMD2<Float>, elements: Set<String>)] {
        try String(contentsOf: project.appending(path: "Samples/\(name)_pieces.txt"), encoding: .utf8).split(separator: "\n").map { line in
            let w = line.split(separator: " ")
            return (SIMD2(Float(w[0])!, Float(w[1])!), Set(w[2].split(separator: ",").map(String.init)))
        }
    }

    /// How high the camera was above some of the tables, in millimetres.
    static let heights: [String: Float] = ["05": 310, "07": 309, "10": 301, "11": 386]
    /// Share of the parts on each table of which at least one lights up for sure. On the last one many clear pieces lie on top of each other.
    static let shares: [String: Double] = ["05": 0.78, "07": 0.72, "10": 0.74, "11": 0.5]

    @Test(arguments: heights.keys.sorted()) func piecesOnARealTable(name: String) throws {
        let (numbers, finder) = try #require(Self.kit), (live, flash, _) = try pictures(name), places = try places(name), unclear = places.filter { $0.elements.contains("?") }
        let camera = try #require(finder.survey(flash, isFlash: true)?.camera)
        let room = Look(live, isFlash: false, camera: camera, light: finder.light(in: live, isFlash: false)), flashed = Look(flash, isFlash: true, camera: camera, room: room, light: finder.light(in: flash, isFlash: true))
        #expect(abs(camera.distance / Self.heights[name]! - 1) < 0.012 && camera.tilt < 3)
        // As in the app, for a step that needs one of each: the flash is for parts that room light shows no sure place of.
        var right = 0, wrong: [String] = [], lit = 0, flashes = 0
        let wanted = Set(places.flatMap(\.elements)).intersection(numbers).sorted()
        for n in wanted {
            let id = numbers.firstIndex(of: n)!, there = places.filter { $0.elements.contains(n) }
            var sure = finder.find(id, in: room).filter { $0.certainty == .sure }
            if sure.isEmpty { flashes += 1; sure = finder.find(id, in: flashed).filter { $0.certainty == .sure } }
            sure.removeAll { f in unclear.contains { simd_distance($0.at, f.middle) < 45 } }
            // The cable is so long that any point on it will do.
            let bad = sure.filter { f in !there.contains { t in simd_distance(t.at, f.middle) < 30 || finder.parts[id].isFlexible && f.outline.contains { simd_distance($0, t.at) < 40 } } }
            right += sure.count - bad.count
            wrong += bad.map { "\(n) at \(Int($0.middle.x)),\(Int($0.middle.y))" }
            if bad.count < sure.count { lit += 1 }
        }
        print("sample \(name): \(lit) of \(wanted.count) parts lit up, \(right) lights right, \(wrong.count) wrong \(wrong), \(flashes) parts needed the flash")
        #expect(Double(lit) > Self.shares[name]! * Double(wanted.count) && Double(wrong.count) < 0.06 * Double(right) && Double(flashes) < 0.8 * Double(wanted.count))
    }

    /// Nothing is taken for granted: every picture tells by itself how high the camera is, and corrects what was believed before.
    @Test(arguments: heights.keys.sorted()) func heightOfARealTable(name: String) throws {
        let (_, finder) = try #require(Self.kit), (live, flash, _) = try pictures(name), right = Self.heights[name]!
        for (photo, isFlash, k) in [(live, false, 0), (live, false, 0.8), (flash, true, 1.25)] as [(Photo, Bool, Float)] {
            var known: TableCamera?
            if k > 0 { known = Self.camera(photo, name); known!.distance *= k }
            let new = try #require(finder.survey(photo, isFlash: isFlash, known: known)), c = new.camera
            #expect(new.isSure && abs(c.distance / right - 1) < 0.022 && c.tilt < 3.5, "\(c.distance) mm, \(c.tilt)°, known \(known?.distance ?? 0), flash \(isFlash)")
        }
    }

    private static func camera(_ p: Photo, _ name: String) -> TableCamera {
        TableCamera(focal: TableCamera.focal(width: p.width, height: p.height), center: SIMD2(Float(p.width), Float(p.height)) / 2, up: simd_normalize(SIMD3(-0.022, 0.002, -1)), distance: heights[name]!)
    }

    @Test func missingPartsStayDark() throws {
        let (numbers, finder) = try #require(Self.kit), (live, _, _) = try pictures("07"), present = Set(try places("07").flatMap(\.elements))
        let look = Look(live, isFlash: false, camera: Self.camera(live, "07"))
        let absent = numbers.indices.filter { !present.contains(numbers[$0]) && finder.parts[$0].shape != nil }, some = stride(from: 0, to: absent.count, by: 9).map { absent[$0] }
        #expect(some.count { k in finder.find(k, in: look).contains { $0.certainty == .sure } } <= 1)
    }

    /// Clear orange shows the table, other pieces and its own edges further down.
    @Test func clearPiecesAreFound() throws {
        let (numbers, finder) = try #require(Self.kit), (live, flash, _) = try pictures("11"), places = try places("11"), camera = try #require(finder.survey(flash, isFlash: true)?.camera)
        let look = Look(flash, isFlash: true, camera: camera, room: Look(live, isFlash: false, camera: camera, light: finder.light(in: live, isFlash: false)), light: finder.light(in: flash, isFlash: true))
        var right = 0, wrong = 0
        for n in ["6514005", "6514064", "6507986"] {
            let there = places.filter { $0.elements.contains(n) }
            for f in finder.find(numbers.firstIndex(of: n)!, in: look) where f.certainty == .sure {
                if there.contains(where: { simd_distance($0.at, f.middle) < 30 }) { right += 1 } else { wrong += 1 }
            }
        }
        print("clear pieces: \(right) lights right, \(wrong) wrong")
        #expect(right >= 14 && wrong <= 2)
    }

    @Test func theOrangeCableIsFound() throws {
        let (numbers, finder) = try #require(Self.kit), (_, flash, _) = try pictures("07"), id = try #require(finder.parts.first { $0.shape == nil && $0.isKnown }?.id)
        let look = Look(flash, isFlash: true, camera: Self.camera(flash, "07"))
        #expect(finder.find(id, in: look).count == 1, "\(numbers[id])")
        // From above, its end looks like an axle.
        let axle = try #require(numbers.firstIndex(of: "6130007"))
        #expect(finder.find(axle, in: look).isEmpty)
    }

    /// The app looks for several parts at once, and measures the light and the camera meanwhile. All of it shares the graphics processor.
    @Test func workAtTheSameTimeChangesNothing() async throws {
        let (numbers, finder) = try #require(Self.kit), (live, _, _) = try pictures("10"), camera = Self.camera(live, "10"), light = finder.light(in: live, isFlash: false)
        let ids = Set(try places("10").flatMap(\.elements)).sorted().compactMap { numbers.firstIndex(of: $0) }.prefix(12)
        func words(_ id: Int, _ look: Look) -> String { finder.find(id, in: look).map { "\($0.middle) \($0.score) \($0.chance)" }.joined(separator: ", ") }
        let look = Look(live, isFlash: false, camera: camera, light: light), alone = ids.map { words($0, look) }, stand = finder.survey(live, isFlash: false, known: camera)?.camera
        let fresh = Look(live, isFlash: false, camera: camera, light: light)
        await withTaskGroup(of: Bool.self) { group in
            for (id, right) in zip(ids, alone) { group.addTask { words(id, fresh) == right } }
            group.addTask { finder.survey(live, isFlash: false, known: camera)?.camera == stand }
            group.addTask { (0..<5).allSatisfy { _ in finder.light(in: live, isFlash: false) == light } }
            for await isSame in group { #expect(isSame) }
        }
    }

    @Test(arguments: ["01", "04", "09", "10"]) func photosFitTheLivePicture(name: String) throws {
        let m = try pictures(name).mapping
        #expect(m.quality > 0.5 && abs(m.matrix[0][0] - 1) < 0.01 && abs(m.matrix[1][1] - 1.05) < 0.01)
    }

    /// A live picture of 1920 × 1080 shows the middle of what 1920 × 1440 shows.
    @Test func photosFitAWideLivePicture() throws {
        let (live, _, whole) = try pictures("05"), photo = try #require(Photo(contentsOf: project.appending(path: "Samples/05_flash.jpg")))
        let wide = Photo(width: live.width, height: 1080, pixels: Array(live.pixels[(180 * live.width)..<(1260 * live.width)])), m = try #require(PhotoMapping(photo: photo, frame: wide))
        for p in [SIMD2<Float>(300, 400), SIMD2(1600, 500), SIMD2(960, 720), SIMD2(400, 1100), SIMD2(1500, 1000)] { #expect(simd_distance(m(p), whole(p) - SIMD2(0, 180)) < 2) }
    }
}
