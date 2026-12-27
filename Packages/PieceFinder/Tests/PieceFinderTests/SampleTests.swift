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

    @Test(arguments: ["05", "07"]) func piecesOnARealTable(name: String) throws {
        let (numbers, finder) = try #require(Self.kit), (live, flash, _) = try pictures(name), places = try places(name), unclear = places.filter { $0.elements == ["?"] }
        let camera = try #require(finder.survey(flash, isFlash: true)), room = Look(live, isFlash: false, camera: camera), flashed = Look(flash, isFlash: true, camera: camera)
        #expect(abs(camera.distance - 318) < 6 && camera.tilt < 3)
        // As in the app, for a step that needs one of each: the flash is for parts that room light shows no sure place of.
        var right = 0, wrong: [String] = [], lit = 0, flashes = 0
        let wanted = Set(places.flatMap(\.elements)).intersection(numbers).sorted()
        for n in wanted {
            let id = numbers.firstIndex(of: n)!, there = places.filter { $0.elements.contains(n) }
            var sure = finder.find(id, in: room).filter { $0.certainty == .sure }
            if sure.isEmpty { flashes += 1; sure = finder.find(id, in: flashed).filter { $0.certainty == .sure } }
            sure.removeAll { f in unclear.contains { simd_distance($0.at, f.middle) < 45 } }
            let bad = sure.filter { f in !there.contains { simd_distance($0.at, f.middle) < 30 } }
            right += sure.count - bad.count
            wrong += bad.map { "\(n) at \(Int($0.middle.x)),\(Int($0.middle.y))" }
            if bad.count < sure.count { lit += 1 }
        }
        print("sample \(name): \(lit) of \(wanted.count) parts lit up, \(right) lights right, \(wrong.count) wrong \(wrong), \(flashes) parts needed the flash")
        #expect(Double(lit) > 0.7 * Double(wanted.count) && Double(wrong.count) < 0.06 * Double(right) && flashes < wanted.count / 2 + 1)
    }

    @Test func missingPartsStayDark() throws {
        let (numbers, finder) = try #require(Self.kit), (live, _, _) = try pictures("07"), present = Set(try places("07").flatMap(\.elements))
        let look = Look(live, isFlash: false, camera: TableCamera(focal: TableCamera.focal(width: live.width, height: live.height), center: SIMD2(Float(live.width), Float(live.height)) / 2, distance: 317))
        let absent = numbers.indices.filter { !present.contains(numbers[$0]) && finder.parts[$0].shape != nil }, some = stride(from: 0, to: absent.count, by: 9).map { absent[$0] }
        #expect(some.count { k in finder.find(k, in: look).contains { $0.certainty == .sure } } <= 1)
    }

    @Test func theOrangeCableIsFound() throws {
        let (numbers, finder) = try #require(Self.kit), (_, flash, _) = try pictures("07"), id = try #require(finder.parts.first { $0.shape == nil && $0.isKnown }?.id)
        let look = Look(flash, isFlash: true, camera: TableCamera(focal: TableCamera.focal(width: flash.width, height: flash.height), center: SIMD2(Float(flash.width), Float(flash.height)) / 2, distance: 317))
        #expect(finder.find(id, in: look).count == 1, "\(numbers[id])")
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
