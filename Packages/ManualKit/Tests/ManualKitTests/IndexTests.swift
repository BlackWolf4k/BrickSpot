import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

@MainActor @Suite struct IndexTests {
    /// One page with a parts-box picture and a 40 × 20 pixel drawing at half a point per pixel: a left piece, a right one, and paper around them.
    private static func sample(version: Int = ManualIndex.currentVersion, source: String = "test") -> ManualIndex {
        func element(_ id: Int, _ color: RGB, steps: [Int]) -> ManualIndex.Element { .init(id: id, number: "\(4_000_000 + id)", quantity: 2, name: "Part \(id)", color: color, picture: Data(), steps: steps) }
        let grey = RGB(116, 118, 118), red = RGB(200, 3, 5)
        func box(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) -> Data { Contour.packed([[SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1)]]) }
        var map = [Int16](repeating: -1, count: 800)
        for y in 5..<15 { for x in 5..<18 { map[y * 40 + x] = 0 }; for x in 22..<35 { map[y * 40 + x] = 1 } }
        let drawing = ManualIndex.Drawing(step: 3, rect: CGRect(x: 100, y: 200, width: 20, height: 10), width: 40, height: 20, map: PieceMap.packed(map),
                                          pieces: [.init(candidates: [0], isCertain: true, identity: 7, outline: box(5, 5, 18, 15)), .init(candidates: [1, 0], isCertain: false, identity: 8, outline: box(22, 5, 35, 15))])
        let spot = ManualIndex.Spot(rect: CGRect(x: 10, y: 10, width: 30, height: 20), element: 2, quantity: 2, step: 3)
        return ManualIndex(version: version, source: source, elements: [element(0, grey, steps: [1, 3]), element(1, grey, steps: [3]), element(2, red, steps: [3]), element(3, grey, steps: [3]), element(4, grey, steps: [2, 9])],
                           pages: [5: .init(spots: [spot], drawings: [drawing])], stepCount: 9, bags: [1, 3])
    }

    @Test func pointingFindsPiecesAndParts() throws {
        let pointer = PiecePointer(index: Self.sample())
        // Page coordinates run upwards: the drawing's upper left corner is at (100, 210).
        let left = try #require(pointer.hit(at: CGPoint(x: 105, y: 205), page: 5)), right = try #require(pointer.hit(at: CGPoint(x: 114, y: 205), page: 5))
        #expect(left.candidates == [0] && left.isCertain && left.identity == 7 && left.step == 3)
        #expect(right.candidates == [1, 0] && !right.isCertain && right.identity == 8)
        let part = try #require(pointer.hit(at: CGPoint(x: 20, y: 15), page: 5))
        #expect(part.candidates == [2] && part.isCertain && part.identity == nil)
        #expect(pointer.hit(at: CGPoint(x: 100.5, y: 209.5), page: 5) == nil)
        #expect(pointer.hit(at: CGPoint(x: 105, y: 205), page: 6) == nil)
    }

    @Test func slackForgivesNearMisses() {
        let pointer = PiecePointer(index: Self.sample()), beside = CGPoint(x: 102, y: 205)
        #expect(pointer.hit(at: beside, page: 5, slack: 0) == nil)
        #expect(pointer.hit(at: beside, page: 5, slack: 1.5)?.candidates == [0])
    }

    @Test func outlineLiesOnThePiece() throws {
        let pointer = PiecePointer(index: Self.sample()), box = pointer.outline(of: try #require(pointer.hit(at: CGPoint(x: 105, y: 205), page: 5))).boundingBoxOfPath
        // Pixels 5..<18 and 5..<15 at half a point each.
        #expect(abs(box.minX - 102.5) < 0.1 && abs(box.maxX - 109) < 0.1 && abs(box.minY - 202.5) < 0.1 && abs(box.maxY - 207.5) < 0.1)
    }

    /// Element 4 has the right colour too, but step 3 does not ask for it.
    @Test func otherPartsAreTheRestOfTheStep() throws {
        let pointer = PiecePointer(index: Self.sample()), hit = try #require(pointer.hit(at: CGPoint(x: 114, y: 205), page: 5))
        #expect(pointer.others(than: hit).map(\.id) == [3, 2])
    }

    @Test(arguments: [[Int16](), [5], [Int16](repeating: -1, count: 200_000), (0..<5000).map { Int16($0 * 7 % 13 - 1) }]) func mapsSurvivePacking(values: [Int16]) {
        #expect(PieceMap.unpacked(PieceMap.packed(values), count: values.count) == values)
    }

    @Test func savedIndexBelongsToItsManual() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ManualKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manual = folder.appending(path: "manual.pdf"), other = folder.appending(path: "other.pdf")
        try Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 * 31) }).write(to: manual)
        try Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 * 37) }).write(to: other)
        let source = try #require(ManualIndex.fingerprint(of: manual))
        #expect(ManualIndex.load(for: manual) == nil)

        try Self.sample(source: source).save(for: manual, orAt: nil)
        #expect(ManualIndex.load(for: manual)?.elements.count == 5)
        // The same file next to another manual, and one from an older version, count for nothing.
        try FileManager.default.copyItem(at: ManualIndex.fileURL(for: manual), to: ManualIndex.fileURL(for: other))
        #expect(ManualIndex.load(for: other) == nil)
        try Self.sample(version: ManualIndex.currentVersion - 1, source: source).save(for: manual, orAt: nil)
        #expect(ManualIndex.load(for: manual) == nil)
    }

    @Test func indexGoesElsewhereWhenTheFolderIsLocked() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ManualKitTests-\(UUID().uuidString)"), locked = folder.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let manual = locked.appending(path: "manual.pdf"), own = folder.appending(path: "own/index.brickindex")
        try Data(count: 5000).write(to: manual)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: folder)
        }
        #expect(throws: (any Error).self) { try Self.sample().save(for: manual, orAt: nil) }
        try Self.sample().save(for: manual, orAt: own)
        #expect(FileManager.default.fileExists(atPath: own.path))
    }
}

@Suite struct OutlineTests {
    @Test func holesStayOpen() {
        let ring = MaskOutline.path(width: 40, height: 40) { x, y in !((12..<28).contains(x) && (12..<28).contains(y)) }
        #expect(ring.contains(CGPoint(x: 5, y: 20), using: .evenOdd))
        #expect(!ring.contains(CGPoint(x: 20, y: 20), using: .evenOdd))
    }

    @Test func separateAreasGetSeparateOutlines() {
        let pair = MaskOutline.path(width: 60, height: 20) { x, _ in x < 20 || x >= 40 }
        #expect(pair.contains(CGPoint(x: 10, y: 10)) && pair.contains(CGPoint(x: 50, y: 10)) && !pair.contains(CGPoint(x: 30, y: 10)))
    }

    @Test func emptyMasksGiveEmptyPaths() { #expect(MaskOutline.path(width: 10, height: 10) { _, _ in false }.isEmpty) }
}
