import CoreVideo
import Foundation
import Testing
import simd
@testable import PieceFinder

@Suite struct GlanceTests {
    /// Grey with darker squares; `change` paints over it.
    private func picture(_ change: (inout Photo) -> Void = { _ in }) -> Photo {
        var p = Photo(width: 640, height: 480, pixels: (0..<(640 * 480)).map { k in let v: UInt8 = (k % 640 / 40 + k / 640 / 40) % 3 == 0 ? 90 : 210; return SIMD4(v, v, v, 255) })
        change(&p)
        return p
    }

    private func paint(_ p: inout Photo, _ x: Range<Int>, _ y: Range<Int>, _ v: UInt8) { for b in y { for a in x { p.pixels[b * p.width + a] = SIMD4(v, v, v, 255) } } }

    @Test func nothingChanged() { #expect(Glance(picture()).changes(since: Glance(picture())).share() == 0) }

    @Test func moreLightIsNoChange() {
        let brighter = picture { p in for i in p.pixels.indices { let v = UInt8(min(255, Float(p.pixels[i].x) * 1.15)); p.pixels[i] = SIMD4(v, v, v, 255) } }
        #expect(Glance(brighter).changes(since: Glance(picture())).share() < 0.01)
        #expect(Glance(brighter).brightness > Glance(picture()).brightness + 0.05)
    }

    @Test func takenPieceIsNoticedWhereItLay() {
        let changes = Glance(picture { paint(&$0, 200..<280, 160..<200, 255) }).changes(since: Glance(picture { paint(&$0, 200..<280, 160..<200, 40) }))
        func box(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>) -> [SIMD2<Float>] { [SIMD2(x.lowerBound, y.lowerBound), SIMD2(x.upperBound, y.lowerBound), SIMD2(x.upperBound, y.upperBound), SIMD2(x.lowerBound, y.upperBound)].map { $0 / SIMD2(640, 480) } }
        #expect(changes.share(within: box(200...280, 160...200)) > 0.9)
        #expect(changes.share(within: box(400...480, 160...200)) == 0)
        // Smaller than a cell of the glance.
        #expect(changes.share(within: box(241...246, 181...186)) == 1)
        #expect(!changes.reachesIn)
    }

    @Test func changesNextToAPieceAreTold() {
        let changes = Glance(picture { paint(&$0, 200..<280, 160..<200, 255); paint(&$0, 400..<480, 300..<340, 255) }).changes(since: Glance(picture { paint(&$0, 200..<280, 160..<200, 40); paint(&$0, 400..<480, 300..<340, 40) }))
        func box(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>) -> [SIMD2<Float>] { [SIMD2(x.lowerBound, y.lowerBound), SIMD2(x.upperBound, y.lowerBound), SIMD2(x.upperBound, y.upperBound), SIMD2(x.lowerBound, y.upperBound)].map { $0 / SIMD2(640, 480) } }
        let one = box(200...280, 160...200), other = box(400...480, 300...340)
        #expect(changes.share(outside: []) == changes.share())
        #expect(abs(changes.share(outside: [one]) - changes.share() / 2) < 0.003)
        #expect(changes.share(outside: [one, other]) == 0)
    }

    @Test func movedCameraIsNoArm() {
        func bricks(movedBy m: Int) -> Photo { picture { p in for y in 0..<12 { for x in 0..<16 { paint(&p, (x * 40 + 4 + m)..<(x * 40 + 22 + m), (y * 40 + 6)..<(y * 40 + 28), UInt8(40 + (x * 7 + y * 5) % 11 * 12)) } } } }
        #expect(Glance(bricks(movedBy: 10)).changes(since: Glance(bricks(movedBy: 0))).isAllOver)
        let arm = Glance(picture { paint(&$0, 0..<300, 200..<290, 150) }).changes(since: Glance(picture()))
        #expect(arm.reachesIn && !arm.isAllOver)
        #expect(!Glance(picture()).changes(since: Glance(picture())).isAllOver)
    }

    /// A few bricks on a large table do not fill much of the picture, but all of them move at once.
    @Test func movedCameraIsNoticedByFewPieces() {
        func table(_ pieces: [(Int, Int)], movedBy m: Int = 0) -> Glance {
            var p = Photo(width: 640, height: 480, pixels: .init(repeating: SIMD4(210, 210, 210, 255), count: 640 * 480))
            for (x, y) in pieces { paint(&p, (x + m)..<(x + m + 40), y..<(y + 22), 60) }
            return Glance(p)
        }
        let pieces = [(100, 100), (240, 130), (180, 260), (330, 210), (400, 330)], before = table(pieces)
        #expect(table(pieces, movedBy: 30).changes(since: before).share() < 0.06 && table(pieces, movedBy: 30).hasMoved(since: before))
        #expect(!table(pieces).hasMoved(since: before))
        // One was taken, or one more was put there.
        #expect(!table(Array(pieces.dropLast())).hasMoved(since: before))
        #expect(!before.hasMoved(since: table(Array(pieces.dropLast()))))
    }

    @Test func pausedCameraIsBlurred() {
        #expect(!picture().isBlurred)
        let soft = (0..<(640 * 480)).map { k -> SIMD4<UInt8> in let v = UInt8(130 + 70 * sin(Float(k % 640) / 60) * cos(Float(k / 640) / 60)); return SIMD4(v, v, v, 255) }
        #expect(Photo(width: 640, height: 480, pixels: soft).isBlurred)
    }

    @Test func armReachesIn() {
        #expect(Glance(picture { paint(&$0, 0..<300, 200..<290, 150) }).changes(since: Glance(picture())).reachesIn)
        // Of the same size, but in the middle of the table.
        #expect(!Glance(picture { paint(&$0, 150..<450, 200..<290, 150) }).changes(since: Glance(picture())).reachesIn)
    }

    @Test func frameAndPhotoLookTheSame() throws {
        let p = picture { for i in 0..<($0.width * 100) { $0.pixels[i] = SIMD4(200, 120, 40, 255) } }, buffer = try #require(Toy.frame(p))
        #expect(try #require(Photo(buffer)).pixels == p.pixels)
        #expect(try #require(Glance(buffer)).changes(since: Glance(p)).share() == 0)
    }
}

@Suite struct MappingTests {
    private static func darker(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> { SIMD4(UInt8(Float(c.x) * 0.8), UInt8(Float(c.y) * 0.8), UInt8(Float(c.z) * 0.8), 255) }

    @Test func photoIsLaidOverTheLivePicture() throws {
        // The same table with more light, stretched and moved as an iPhone does it.
        let table = Toy.photo(SearchTests.pieces, Toy.camera()), w = table.width, h = table.height
        let known = try #require(PhotoMapping(photo: table, frame: table)), stretch = SIMD2<Float>(0.985, 1.045), shift = SIMD2<Float>(11, -24)
        #expect(simd_distance(known(SIMD2(300, 200)), SIMD2(300, 200)) < 0.3 && known.quality > 0.9)
        var frame = Photo(width: w, height: h, pixels: [SIMD4<UInt8>](repeating: SIMD4(200, 200, 200, 255), count: w * h))
        for y in 0..<h { for x in 0..<w {
            let q = (SIMD2(Float(x), Float(y)) + 0.5 - shift) / stretch, i = Int(q.x), j = Int(q.y)
            if i >= 0, j >= 0, i < w, j < h, q.x >= 0, q.y >= 0 { frame.pixels[y * w + x] = Self.darker(table.pixels[j * w + i]) }
        } }
        let a = try #require(PhotoMapping(photo: table, frame: frame))
        for p in [SIMD2<Float>(150, 150), SIMD2(1000, 200), SIMD2(600, 450), SIMD2(200, 800), SIMD2(1050, 700)] { #expect(simd_distance(a(p), p * stretch + shift) < 1.2, "\(a(p)) instead of \(p * stretch + shift)") }
        var laid = table.warped(by: a, width: w, height: h)
        for i in laid.pixels.indices { laid.pixels[i] = Self.darker(laid.pixels[i]) }
        // The rim stays empty.
        let inside = [SIMD2<Float>(0.03, 0.03), SIMD2(0.97, 0.03), SIMD2(0.97, 0.97), SIMD2(0.03, 0.97)]
        #expect(Glance(laid).changes(since: Glance(frame)).share(within: inside) < 0.005)
    }

    @Test func differentTablesDoNotFit() {
        let other = Toy.photo([SearchTests.piece(15, 0, 0, 33)], Toy.camera())
        #expect(PhotoMapping(photo: Toy.photo(SearchTests.pieces, Toy.camera()), frame: other) == nil)
    }
}
