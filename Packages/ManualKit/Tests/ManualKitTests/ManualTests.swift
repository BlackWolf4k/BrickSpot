import BrickParts
import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

private let manual = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../Manuals/10367/6597293.pdf").standardizedFileURL

private let shapes = manual.appending(path: "../../../Library").standardizedFileURL

/// Runs on the manual of set 10367 when it lies in the project's `Manuals` folder.
@Suite(.enabled(if: FileManager.default.fileExists(atPath: manual.path))) struct ManualTests {
    static let source = Result { try ManualSource(url: manual) }
    static let structure = source.map { ManualStructure.read($0) }

    @Test func partsAndStepsAreComplete() throws {
        let s = try Self.structure.get()
        #expect(s.inventory.count == 301)
        #expect(s.inventory.map(\.quantity).reduce(0, +) == 1202)
        #expect(s.inventory.allSatisfy { $0.elementID != nil })
        #expect(s.steps.stepNumbers == Array(1...318))
        #expect(s.steps.buildPages == 10...201)
        #expect(s.steps.bags == [1, 24, 53, 76, 107, 130, 161, 195, 249])
        #expect(s.parts.allSatisfy { $0.match != nil })
        // What the steps call for has to add up to what is in the box, for nearly every part.
        var used = [Int](repeating: 0, count: s.inventory.count)
        for list in s.needs.values { for n in list { used[n.entry] += n.quantity } }
        #expect(used.indices.filter { used[$0] == s.inventory[$0].quantity }.count >= 270)
    }

    @Test func onlyTheBuildIsAnalysed() throws {
        let s = try Self.structure.get(), drawings = s.drawings(try Self.source.get())
        // Three pictures show a part in its true size, for measuring.
        #expect(drawings.count == 648)
        #expect(drawings.allSatisfy { (10...201).contains($0.page) })
        #expect(Set(drawings.map(\.step)) == Set(1...318))
    }

    @Test func firstStepsAreRecognised() throws {
        let s = try Self.structure.get(), r = Recognizer(s), drawings = s.drawings(try Self.source.get(), pages: [10])
        #expect(Set(drawings.map(\.step)) == [1, 2, 3, 4])
        var wrong: [String] = [], certain = 0
        try r.indexer().run(drawings) { report in
            let needed = Set((s.needs[report.indexed.drawing.step] ?? []).map(\.entry))
            for (g, p) in report.indexed.pieces.enumerated() {
                guard p.isCertain else { continue }
                certain += 1
                if !needed.contains(p.candidates[0]) { wrong.append("step \(report.indexed.drawing.step), piece \(g)") }
            }
        }
        #expect(certain >= 8)
        #expect(wrong.isEmpty)
    }

    /// What the steps need is known before the first drawing is read, and nothing is saved.
    @Test func canBeUsedWhileItIsRead() async throws {
        let folder = manual.deletingLastPathComponent(), before = try Self.contents(of: folder)
        let s = try Self.structure.get(), pages = Set(s.drawings(try Self.source.get()).map(\.page)).sorted(), early = Array(pages.prefix(6))
        let (readings, sink) = AsyncStream.makeStream(of: ManualImporter.Reading.self)
        let work = Task.detached { try ManualImporter.read(manual, library: PartLibrary(folder: shapes), early: { sink.yield($0) }) }
        var all: [ManualImporter.Reading] = []
        for await reading in readings {
            all.append(reading)
            if reading.unread.count <= pages.count - early.count { break }
        }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }

        let first = try #require(all.first), last = try #require(all.last)
        #expect(first.unread == Set(pages))
        #expect(first.index.pages.values.allSatisfy { $0.drawings.isEmpty })
        #expect(first.index.elements.count == 301)
        #expect(first.index.elements.allSatisfy { !$0.name.isEmpty && !$0.picture.isEmpty })
        let known = first.index.pages.keys.flatMap { first.index.needs(ofPage: $0) }, needed = s.needs.values.joined()
        #expect(known.map(\.count).reduce(0, +) == needed.map(\.quantity).reduce(0, +))
        #expect(zip(all, all.dropFirst()).allSatisfy { $1.unread.isStrictSubset(of: $0.unread) })
        // A page is either finished or has no drawings yet.
        #expect(last.unread == Set(pages.dropFirst(early.count)))
        for page in pages { #expect((last.index.pages[page]?.drawings ?? []).isEmpty == last.unread.contains(page)) }
        let after = try Self.contents(of: folder)
        #expect(after == before)
    }

    /// Names, sizes and dates of the files in a folder.
    private static func contents(of folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]).map { file in
            let v = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return "\(file.lastPathComponent) \(v.fileSize ?? 0) \(v.contentModificationDate ?? .distantPast)"
        }.sorted()
    }

    /// The parts box of a step says exactly what can be picked in it.
    @Test func stepsAddUpToTheirPartsBoxes() throws {
        let library = PartLibrary(folder: shapes)
        let s = try Self.structure.get(), drawings = s.drawings(try Self.source.get(), pages: Array(10...60))
        var most: [Int: [Int: Int]] = [:]
        try Recognizer(s, library: library).indexer().run(drawings) { r in
            var count: [Int: Int] = [:]
            for (k, p) in r.indexed.pieces.enumerated() where r.indexed.areas[k] >= 40 { count[p.candidates[0], default: 0] += 1 }
            most[r.indexed.drawing.step, default: [:]].merge(count) { max($0, $1) }
        }
        var wanted = 0, found = 0
        for (step, have) in most {
            let needs = s.needs[step] ?? []
            #expect(Set(have.keys).isSubset(of: Set(needs.map(\.entry))), "step \(step)")
            for n in needs { wanted += n.quantity; found += have[n.entry] ?? 0; #expect((have[n.entry] ?? 0) <= n.quantity, "step \(step)") }
        }
        // Some pieces are hidden in the drawings. Without exact shapes a few more are missed.
        #expect(Float(found) > (library == nil ? 0.8 : 0.88) * Float(wanted), "\(found) of \(wanted)")
    }

    /// Step 229 needs three pieces and has three red outlines. Two of the pieces would also fit into the same one.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: shapes.appending(path: "LDraw/complete.zip").path))) func everyRedOutlineHasItsPiece() throws {
        let s = try Self.structure.get(), drawings = s.drawings(try Self.source.get(), pages: [154])
        var found: [String: ClosedRange<Int>] = [:]
        try Recognizer(s, library: PartLibrary(folder: shapes)).indexer().run(drawings) { r in
            let d = r.indexed
            guard d.drawing.step == 229 else { return }
            for (k, p) in d.pieces.enumerated() where d.areas[k] >= 40 {
                let columns = d.pieceOfPixel.indices.lazy.filter { Int(d.pieceOfPixel[$0]) == k }.map { $0 % d.drawing.width }
                if let first = columns.min(), let last = columns.max(), let number = s.inventory[p.candidates[0]].elementID { found[number] = first...last }
            }
        }
        // From left to right: the pin with a ball, the short pin, and the one that clicks.
        let ball = try #require(found["6344752"]), short = try #require(found["6395635"]), click = try #require(found["4213374"])
        #expect(ball.upperBound < short.lowerBound && short.upperBound < click.lowerBound, "\(found)")
    }

    @Test func otherPDFsAreTurnedDown() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "ManualKitTests-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.fill([CGRect(x: 50, y: 50, width: 80, height: 40)]); context.endPDFPage(); context.closePDF()
        #expect(throws: ManualError.self) { try ManualImporter.run(file) }
        #expect(!FileManager.default.fileExists(atPath: ManualIndex.fileURL(for: file).path))
    }
}
