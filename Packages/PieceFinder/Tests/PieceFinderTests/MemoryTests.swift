import Foundation
import Testing
import simd
@testable import PieceFinder

@Suite struct MemoryTests {
    /// A light table with dark pieces of 40 × 40 pixels at the given places.
    private func table(_ pieces: [SIMD2<Int>]) -> Glance {
        var p = Photo(width: 640, height: 480, pixels: .init(repeating: SIMD4(210, 210, 210, 255), count: 640 * 480))
        for m in pieces { for y in (m.y - 20)..<(m.y + 20) { for x in (m.x - 20)..<(m.x + 20) { p.pixels[y * 640 + x] = SIMD4(60, 60, 60, 255) } } }
        return Glance(p)
    }

    private func place(_ m: SIMD2<Int>, isSure: Bool = true) -> Place {
        let size = SIMD2<Float>(640, 480), c = SIMD2(Float(m.x), Float(m.y))
        return Place(isSure: isSure, outline: [SIMD2(-20, -20), SIMD2(20, -20), SIMD2(20, 20), SIMD2(-20, 20)].map { (c + $0) / size }, middle: c / size, wasSure: isSure)
    }

    private let a = SIMD2(100, 100), b = SIMD2(300, 200), c = SIMD2(500, 400)

    /// Adds what a search for a part brings, as the app does it.
    private func learn(_ memory: inout TableMemory, _ places: [Place], of part: Int, isFlash: Bool = false) throws { memory.learn(places, from: try #require(memory.errand(for: part, isFlash: isFlash))) }

    @Test func placesCountUntilSomethingChangesThere() throws {
        var memory = TableMemory()
        memory.begin(table([a, b, c]))
        try learn(&memory, [place(a), place(b)], of: 7)
        #expect(memory.places(of: 7, now: table([a, b, c])) == [place(a), place(b)])
        #expect(memory.count(of: [7, 8], now: table([a, b, c])) == 1)
        // One of them is taken away; another part of the table does not matter.
        #expect(memory.places(of: 7, now: table([b])) == [place(b)])
        // A new look at the table forgets it for good, even if something of the same shape comes to lie there again.
        memory.begin(table([b, c]))
        #expect(memory.places(of: 7, now: table([a, b, c])) == [place(b)])
        memory.forget()
        #expect(memory.places(of: 7, now: table([a, b, c])).isEmpty)
    }

    @Test func onlyWhatHasChangedIsSearchedAgain() throws {
        var memory = TableMemory()
        #expect(memory.errand(for: 1, isFlash: false) == nil)
        memory.begin(table([a, b]))
        #expect(try #require(memory.errand(for: 1, isFlash: false)).cells == nil)
        try learn(&memory, [place(a)], of: 1)
        #expect(memory.errand(for: 1, isFlash: false) == nil)
        // A photo with flash has not been searched yet, and neither has anybody looked for the other part.
        memory.flash()
        #expect(memory.errand(for: 1, isFlash: true) != nil && memory.errand(for: 2, isFlash: false) != nil)
        // A piece has come to the table; only the place where it lies is new.
        memory.begin(table([a, b, c]))
        let cells = try #require(memory.errand(for: 1, isFlash: false)?.cells)
        #expect(cells.share(within: place(c).outline) == 1 && cells.share(within: place(a).outline) == 0 && cells.count(where: { $0 }) < 40)
        try learn(&memory, [place(c)], of: 1)
        #expect(Set(memory.places(of: 1, now: table([a, b, c])).map(\.middle)) == Set([place(a), place(c)].map(\.middle)))
        // Nothing has changed since then.
        memory.begin(table([a, b, c]))
        #expect(memory.errand(for: 1, isFlash: false) == nil)
        memory.forget()
        memory.begin(table([a, b, c]))
        #expect(try #require(memory.errand(for: 1, isFlash: false)).cells == nil)
    }

    /// A search may come to its end when nobody waits for it any more.
    @Test func lateFindsCountAsLongAsTheTableIsTheSame() throws {
        var memory = TableMemory()
        memory.begin(table([a, b]))
        let first = try #require(memory.errand(for: 1, isFlash: false))
        #expect(memory.isCurrent(first))
        memory.begin(table([a]))
        let second = try #require(memory.errand(for: 1, isFlash: false))
        #expect(!memory.isCurrent(first) && memory.isCurrent(second))
        memory.forget()
        #expect(!memory.isCurrent(second))
    }

    @Test func theFlashSettlesDoubts() throws {
        var memory = TableMemory()
        let now = table([a, b, c])
        memory.begin(now)
        memory.flash()
        try learn(&memory, [place(a), place(b, isSure: false)], of: 1)
        #expect(memory.places(of: 1, now: now) == [place(a), place(b, isSure: false)])
        // One doubt less, and another one; what was sure is doubtful if the flash does not show it at all.
        try learn(&memory, [place(b), place(c, isSure: false)], of: 1, isFlash: true)
        #expect(memory.places(of: 1, now: now) == [place(b), place(c, isSure: false), place(a).doubted])
        // A search in room light that takes longer than that only counts where it is sure, and only for sure where the flash saw something.
        let (second, third) = (try #require(memory.errand(for: 2, isFlash: false)), try #require(memory.errand(for: 3, isFlash: false)))
        try learn(&memory, [place(a, isSure: false), place(b, isSure: false)], of: 2, isFlash: true)
        memory.learn([place(b), place(c, isSure: false)], from: second)
        #expect(memory.places(of: 2, now: now) == [place(b), place(a, isSure: false)])
        try learn(&memory, [place(a, isSure: false)], of: 3, isFlash: true)
        memory.learn([place(b)], from: third)
        #expect(memory.places(of: 3, now: now) == [place(a, isSure: false), place(b).doubted])
    }

    @Test func theFlashSavesTheSearchInRoomLight() throws {
        var memory = TableMemory()
        memory.begin(table([a, b]))
        memory.flash()
        try learn(&memory, [place(a)], of: 1, isFlash: true)
        #expect(memory.errand(for: 1, isFlash: false) == nil && memory.errand(for: 1, isFlash: true) == nil)
        // Except where something has changed since.
        memory.begin(table([a, b, c]))
        let cells = try #require(memory.errand(for: 1, isFlash: false)?.cells)
        #expect(cells.share(within: place(c).outline) == 1 && cells.share(within: place(a).outline) == 0)
        try learn(&memory, [place(c)], of: 1)
        #expect(memory.errand(for: 1, isFlash: false) == nil && memory.places(of: 1, now: table([a, b, c])).count == 2)
        // A search in room light, though, leaves something for the flash to do.
        try learn(&memory, [place(a)], of: 2)
        #expect(memory.errand(for: 2, isFlash: true) != nil)
    }

    /// If pieces are missing, room light is searched all over, and may add what the flash does not show.
    @Test func roomLightAddsToThePhoto() throws {
        var memory = TableMemory()
        let d = SIMD2(100, 400), now = table([a, b, c, d])
        memory.begin(now)
        memory.flash()
        try learn(&memory, [place(a), place(b, isSure: false)], of: 1, isFlash: true)
        #expect(memory.errand(for: 1, isFlash: false) == nil)
        let all = try #require(memory.errand(for: 1, isFlash: false, thorough: true))
        #expect(all.cells == nil)
        // One place that both know, one that settles a doubt, one that is new, and a doubtful one that does not count.
        memory.learn([place(a), place(b), place(c), place(d, isSure: false)], from: all)
        #expect(Set(memory.places(of: 1, now: now).filter(\.isSure).map(\.middle)) == Set([place(a), place(b)].map(\.middle)))
        #expect(memory.places(of: 1, now: now).filter { !$0.isSure } == [place(c).doubted])
        // Once is enough, until something changes; then both have to look there, and the photo has no say in it.
        #expect(memory.errand(for: 1, isFlash: false, thorough: true) == nil)
        let more = SIMD2(500, 100), later = table([a, b, c, d, more])
        memory.begin(later)
        let cells = try #require(memory.errand(for: 1, isFlash: false, thorough: true)?.cells)
        #expect(cells.share(within: place(more).outline) == 1 && cells.share(within: place(c).outline) == 0)
        try learn(&memory, [place(more)], of: 1)
        #expect(memory.places(of: 1, now: later).filter(\.isSure).count == 3)
        // The next photo has the last word.
        memory.flash()
        memory.learn([place(a), place(b), place(c), place(more)], from: try #require(memory.errand(for: 1, isFlash: true)))
        #expect(memory.places(of: 1, now: later).filter(\.isSure).count == 4)
    }

    /// What goes into a table that somebody has checked: all they said, the lights they left alone, and nothing that has changed since.
    @Test func checkedTablesHoldAllMarks() throws {
        var memory = TableMemory()
        let now = table([a, b, c]), size = SIMD2<Float>(640, 480), d = SIMD2(100, 400)
        func marks(_ now: Glance, with parts: [Int] = []) -> [CheckedTable.Mark] { memory.marks(with: parts, now: now, in: size).first?.marks ?? [] }
        memory.begin(now)
        try learn(&memory, [place(a), place(b), place(d)], of: 1)
        #expect(marks(now).isEmpty && memory.answerCount(now: now) == 0)
        #expect(marks(now, with: [1]).map(\.kind) == [.lit, .lit, .lit])
        // One light is right, one is wrong, one is left alone, and a piece was missed.
        _ = memory.tell(place(a), of: 1, isThere: true, now: now)
        _ = memory.tell(place(b), of: 1, isThere: false, now: now)
        let pointed = SIMD2<Float>(505, 410), answer = memory.tell(Place(isSure: true, outline: place(c).outline, middle: pointed / size, wasSure: nil), of: 1, isThere: true, now: now)
        #expect(marks(now).map(\.kind) == [.right, .wrong, .missed, .lit] && memory.answerCount(now: now) == 3)
        #expect(marks(now)[2].outline.isEmpty && marks(now)[2].wasSure == nil && marks(now)[0].outline.count == 4 && marks(now)[0].wasSure == true)
        // Once its outline is known, it still counts where somebody pointed.
        memory.correct(answer, to: Place(isSure: true, outline: place(c).outline, middle: place(c).middle, wasSure: nil))
        #expect(marks(now)[2].outline.count == 4 && SIMD2(marks(now)[2].x, marks(now)[2].y) == SIMD2(505, 410))
        // The piece that was missed is taken away.
        #expect(marks(table([a, b])).map(\.kind) == [.right, .wrong, .lit])
        memory.takeBack(answer)
        #expect(marks(now).map(\.kind) == [.right, .wrong, .lit])

        // To a file and back.
        let camera = TableCamera(focal: 1442, center: SIMD2(960, 720), up: simd_normalize(SIMD3(0.01, -0.02, -1)), distance: 394.25)
        var cells = [Bool](repeating: false, count: Glance.columns * Glance.rows)
        cells[70] = true
        let checked = CheckedTable(time: .now, camera: camera, pieces: [.init(element: "6514005", name: "Clear orange plate 1 × 2", marks: marks(now))], changedSinceFlash: cells)
        let file = try #require(checked.data)
        #expect(try CheckedTable(from: file) == checked)
        #expect(checked.changedSinceFlash == [70])
        // The picture with the marks on it differs from the one without.
        let photo = Photo(width: 640, height: 480, pixels: .init(repeating: SIMD4(210, 210, 210, 255), count: 640 * 480)), drawn = try #require(checked.drawn(on: photo).flatMap { Photo($0) })
        #expect(drawn.width == 640 && drawn.height == 480 && drawn.pixels[100 * 640 + 80] != photo.pixels[0] && drawn.pixels[300 * 640 + 320] == photo.pixels[0])
    }

    /// While pieces are taken, one photo with flash serves many pages.
    @Test func anOlderPhotoStillCounts() throws {
        var memory = TableMemory()
        #expect(memory.errand(for: 1, isFlash: true) == nil)
        memory.begin(table([a, b]))
        #expect(memory.errand(for: 1, isFlash: true) == nil)
        memory.flash()
        // One piece is taken, and another one shows up.
        let now = table([b, c])
        memory.begin(now)
        let old = try #require(memory.errand(for: 1, isFlash: true))
        #expect(old.cells == nil && memory.isCurrent(old))
        memory.learn([place(a), place(b)], from: old)
        #expect(memory.places(of: 1, now: now) == [place(b)] && memory.errand(for: 1, isFlash: true) == nil)
        // Room light only has to tell what the photo cannot know.
        let new = try #require(memory.errand(for: 1, isFlash: false)), cells = try #require(new.cells)
        #expect(cells.share(within: place(a).outline) == 1 && cells.share(within: place(c).outline) == 1 && cells.share(within: place(b).outline) == 0)
        memory.learn([place(c)], from: new)
        #expect(Set(memory.places(of: 1, now: now).map(\.middle)) == Set([place(b), place(c)].map(\.middle)))
        // The other way round: what the photo does not show is doubtful, unless it was not there yet.
        try learn(&memory, [place(b), place(c)], of: 2)
        try learn(&memory, [], of: 2, isFlash: true)
        #expect(memory.places(of: 2, now: now) == [place(c), place(b).doubted])
        // The next photo.
        memory.flash()
        #expect(!memory.isCurrent(old) && memory.errand(for: 1, isFlash: true)?.cells?.share(within: place(c).outline) == 1)
    }

    @Test func otherLightIsWorthAnotherSearch() throws {
        var memory = TableMemory()
        let now = table([a, b])
        memory.begin(now)
        memory.flash()
        try learn(&memory, [place(a)], of: 1)
        try learn(&memory, [place(a)], of: 2, isFlash: true)
        memory.searchAgain(isFlash: false)
        // What the flash has shown does not depend on the light in the room.
        #expect(try #require(memory.errand(for: 1, isFlash: false)).cells == nil && memory.errand(for: 2, isFlash: false) == nil)
        // Until that is done, what was found before holds.
        #expect(memory.places(of: 1, now: now) == [place(a)])
    }

    @Test func onlyWhatMatchesCloselyIsShown() {
        func doubt(_ m: SIMD2<Int>, _ match: Float, _ chance: Float = 0.6) -> Place { let p = place(m, isSure: false); return Place(isSure: false, outline: p.outline, middle: p.middle, match: match, chance: chance, wasSure: false) }
        let close = doubt(a, 0.93), fair = doubt(b, 0.84), poor = doubt(c, 0.6)
        // All sure ones, and doubtful ones from 90 % on.
        #expect([place(c), close, fair].worthShowing == [place(c), close])
        #expect([close, fair, poor].worthShowing == [close])
        // Only if that leaves nothing, those above 80 %.
        #expect([fair, poor].worthShowing == [fair])
        #expect([poor].worthShowing.isEmpty)
        #expect([place(c), fair].worthShowing == [place(c)])
        // What is probably a look-alike is no help next to a sure one.
        let alike = doubt(a, 0.95, 0.3)
        #expect([place(c), alike].worthShowing == [place(c)] && [alike].worthShowing == [alike])
    }

    @Test func lateFindsCountWhereNothingHasChanged() throws {
        var memory = TableMemory()
        memory.begin(table([a, b]))
        let old = try #require(memory.errand(for: 1, isFlash: false))
        memory.begin(table([b]))
        memory.learn([place(a), place(b)], from: old)
        #expect(memory.places(of: 1, now: table([b])) == [place(b)])
        // The camera was moved in the meantime, so they are of no use at all.
        memory.forget()
        memory.learn([place(b)], from: old)
        #expect(memory.places(of: 1, now: table([b])).isEmpty)
    }

    @Test func whatSomebodySaysComesFirst() throws {
        var memory = TableMemory()
        let now = table([a, b, c])
        memory.begin(now)
        try learn(&memory, [place(a), place(b)], of: 1)
        let later = try #require(memory.errand(for: 3, isFlash: false))
        let wrong = memory.tell(place(a), of: 1, isThere: false, now: now), missed = memory.tell(place(c), of: 1, isThere: true, now: now)
        #expect(memory.places(of: 1, now: now) == [place(c), place(b)])
        #expect(memory.isConfirmed(place(c), of: 1) && !memory.isConfirmed(place(a), of: 1) && !memory.isConfirmed(place(c), of: 2))
        // Only for as long as the piece lies there.
        #expect(memory.places(of: 1, now: table([a, b])) == [place(b)])
        memory.takeBack(wrong)
        memory.takeBack(missed)
        #expect(memory.places(of: 1, now: now) == [place(a), place(b)])
        // Searches go on, however much is said in the meantime.
        for _ in 0..<3 { _ = memory.tell(place(c), of: 2, isThere: true, now: now) }
        memory.learn([place(c)], from: later)
        #expect(memory.places(of: 3, now: now) == [place(c)])
    }
}
