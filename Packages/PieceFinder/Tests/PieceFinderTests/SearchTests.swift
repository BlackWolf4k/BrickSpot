import BrickParts
import Foundation
import Testing
import simd
@testable import PieceFinder

@Suite struct ShapeTests {
    @Test func plateRestsOnItsLargeSides() throws {
        let plate = try #require(Shape(title: "Plate  2 x  4", mesh: Toy.mesh(2, 4, hasStuds: true)))
        #expect(plate.poses.count == 2)
        #expect(abs(plate.poses.reduce(0) { $0 + $1.chance } - 1) < 0.01)
        #expect(plate.poses.allSatisfy { abs($0.size.x - 32) < 0.1 && abs($0.size.y - 16) < 0.1 && $0.chance > 0.1 })
        // With its studs up it lies lower.
        #expect(plate.poses[0].turn.act(SIMD3(0, 0, 1)).z > 0.99 && plate.poses[0].height < plate.poses[1].height)
        #expect(plate.kinds.count(where: { $0 == .stud }) == 8 * 32)
    }

    @Test func brickStandsAndLies() throws {
        let brick = try #require(Shape(title: "Brick  2 x  4", mesh: Toy.mesh(2, 4, height: 9.6, hasStuds: true)))
        // On the studs, on the bottom, or rarely on a long side, where its centre of gravity is much higher. Both long sides look the same.
        #expect(brick.poses.count >= 3)
        let side = try #require(brick.poses.first { abs($0.size.y - 11.3) < 0.1 && abs($0.size.x - 32) < 0.1 })
        #expect(side.chance > 0.015 && side.chance < 0.1 && brick.poses[..<2].allSatisfy { abs($0.size.y - 16) < 0.1 && $0.chance > 0.2 })
    }

    /// Whether it lies on one side or on another that looks just the same makes no difference.
    @Test func whatLooksTheSameCountsOnce() throws {
        let brick = try #require(Shape(title: "Brick  1 x  1", mesh: Toy.mesh(1, 1, height: 9.6, hasStuds: true))), first = brick.poses[0]
        // All four sides next to its stud together.
        #expect(abs(first.size.x - 11.3) < 0.1 && abs(first.size.y - 8) < 0.1 && first.chance > 0.8)
        #expect(brick.poses.count { abs($0.size.x - 11.3) < 0.1 } == 1 && abs(brick.poses.reduce(0) { $0 + $1.chance } - 1) < 0.03)
    }

    /// A thin plate now and then stays on its narrow side.
    @Test func plateMayStandOnItsEdge() throws {
        let plate = try #require(Shape(title: "Plate  1 x  4", mesh: Toy.mesh(1, 4, hasStuds: true))), edge = try #require(plate.poses.first { abs($0.size.y - 4.9) < 0.1 })
        #expect(edge.chance < 0.1 && plate.poses[0].chance > 0.5 && !plate.poses.contains { $0.top > 20 })
    }

    /// With a stud below it, a brick lies level on that or leans on it.
    @Test func brickLeansOnAStud() throws {
        let brick = try #require(Shape(title: "Brick  1 x  2", mesh: Toy.mesh(1, 2, height: 9.6, hasStuds: true, hasSideStud: true)))
        // How far the stud is from pointing straight up, in degrees.
        let turns = brick.poses.map { acos(max(-1, min(1, $0.turn.act(SIMD3(1, 0, 0)).z))) * 180 / .pi }
        #expect(turns[0] < 1, "\(turns)")
        #expect(turns.contains { $0 > 179 } && turns.contains { $0 > 140 && $0 < 170 }, "\(turns)")
    }

    /// A rod that rolls comes to rest on any of its many sides. Each of them is rare, but they all look the same.
    @Test func rollingPartsLieInOneWay() throws {
        let rod = try #require(Shape(title: "Rod", mesh: Toy.rod(radius: 2.4, length: 16))), lying = rod.poses.filter { abs($0.size.x - 16) < 0.2 }
        #expect(!lying.isEmpty && lying.allSatisfy { $0.alike > 0.9 }, "\(rod.poses.map { ($0.size, $0.chance, $0.alike) })")
        // The sides of a brick do not.
        let brick = try #require(Shape(title: "Brick  2 x  4", mesh: Toy.mesh(2, 4, height: 9.6, hasStuds: true)))
        #expect(brick.poses.allSatisfy { abs($0.alike - $0.chance) < 0.02 }, "\(brick.poses.map { ($0.size, $0.chance, $0.alike) })")
    }

    /// Lamps leave sharp reflections on round sides, and nobody knows what is printed on a piece. Lines there say little against it.
    @Test func reflectionsAndPrintsSayLittle() throws {
        func weights(_ mesh: Mesh, isPrinted: Bool = false) throws -> Set<Float> {
            let s = try #require(Shape(title: "", mesh: mesh, isPrinted: isPrinted)), p = s.poses[0]
            let v = try #require(PieceView(s, Placement(turn: p.turn, at: SIMD3(0, 0, p.height)), Overhead(focal: 1400, distance: 320)))
            return Set(v.triangles.indices.filter { v.triangles[$0] >= 0 }.map(v.weight(ofStray:)))
        }
        #expect(try weights(Toy.mesh(2, 4, hasStuds: false)) == [1] && weights(Toy.mesh(2, 4, hasStuds: false), isPrinted: true) == [0])
        #expect(try weights(Toy.rod(radius: 2.4, length: 16)) == [0.3])
    }

    /// Whatever nobody can see from above is not even drawn, and that makes no difference.
    @Test func whatIsHiddenIsLeftOut() throws {
        for mesh in [Toy.mesh(2, 4, height: 9.6, hasStuds: true), Toy.mesh(1, 2, height: 9.6, hasStuds: true, hasSideStud: true), Toy.rod(radius: 2.4, length: 16)] {
            let shape = try #require(Shape(title: "", mesh: mesh)), camera = Overhead(focal: 1400, distance: 310)
            for (k, pose) in shape.poses.enumerated() {
                #expect(shape.front(k).triangles.count < shape.normals.count)
                for (at, yaw) in [(SIMD2(0, 0), 0.3), (SIMD2(90, 40), 1.1), (SIMD2(-120, 80), 2.9), (SIMD2(30, -100), 4.4)] as [(SIMD2<Float>, Float)] {
                    let place = Placement(turn: simd_quatf(angle: yaw, axis: SIMD3(0, 0, 1)) * pose.turn, at: SIMD3(at, pose.height))
                    let all = try #require(PieceView(shape, place, camera)), some = try #require(PieceView(shape, place, camera, pose: k))
                    let other = zip(all.triangles, some.triangles).count { ($0 >= 0) != ($1 >= 0) }
                    #expect(other <= 10, "side \(k) at \(at): \(other) of \(all.triangles.count { $0 >= 0 })")
                    #expect(all.outline.count == some.outline.count && abs(all.inner.count - some.inner.count) <= all.inner.count / 50 + 1, "side \(k): \(all.inner.count) and \(some.inner.count)")
                }
            }
        }
    }

    @Test func nothingIsNoShape() { #expect(Shape(title: "", mesh: Mesh()) == nil) }
}

@Suite struct SearchTests {
    static let parts = [
        Toy.part(10, 2, 4, hasStuds: true, .darkGrey, quantity: 2), Toy.part(11, 2, 4, hasStuds: true, .tan), Toy.part(12, 2, 3, hasStuds: true, .darkGrey, quantity: 2),
        Toy.part(13, 1, 4, hasStuds: true, .darkGrey), Toy.part(14, 1, 6, hasStuds: false, .darkTan), Toy.part(15, 2, 6, hasStuds: true, .black, quantity: 2),
        Toy.part(16, 2, 6, hasStuds: true, .darkTan), Toy.part(17, 1, 3, hasStuds: false, .tan),
    ]
    static let finder = Toy.finder(parts)
    static func piece(_ id: Int, _ x: Float, _ y: Float, _ degrees: Float) -> Toy.Piece {
        let p = parts.first { $0.id == id }!
        return Toy.Piece(part: p, color: Toy.Color(rawValue: p.color)!, at: SIMD2(x, y), degrees: degrees)
    }
    /// Everything but the last two parts lies on the table.
    static let pieces = [piece(10, -90, 60, 20), piece(10, 40, -55, 111), piece(11, -30, 50, 75), piece(12, 70, 40, 160), piece(12, -80, -20, 5), piece(13, 10, 5, 48), piece(14, -40, -60, 15), piece(15, 95, -20, 90), piece(15, 25, 70, 3)]
    static let camera = Toy.camera(), look = Look(Toy.photo(pieces, camera), isFlash: true, camera: camera)

    @Test(arguments: [10, 11, 12, 13, 14, 15]) func everyPieceIsFoundWhereItLies(id: Int) {
        let there = Self.pieces.filter { $0.part.id == id }.map { Toy.pixel($0, Self.camera) }, found = Self.finder.find(id, in: Self.look)
        for p in there { #expect(found.contains { simd_distance($0.middle, p) < 4 }, "\(id) at \(p), found \(found.map(\.middle))") }
        // Whatever is called sure has to be right.
        for f in found where f.certainty == .sure { #expect(there.contains { simd_distance($0, f.middle) < 4 }, "\(id) at \(f.middle)") }
        #expect(found.contains { $0.certainty == .sure })
    }

    @Test(arguments: [16, 17]) func absentPiecesAreNotMadeUp(id: Int) { #expect(!Self.finder.find(id, in: Self.look).contains { $0.certainty == .sure }) }

    /// Two of them lie on the table, but something has only changed around one.
    @Test func searchAroundAChange() throws {
        let (near, far) = (Toy.pixel(Self.piece(10, -90, 60, 20), Self.camera), Toy.pixel(Self.piece(10, 40, -55, 111), Self.camera)), size = SIMD2<Float>(Float(Toy.size.x), Float(Toy.size.y))
        let cells = (0..<(Glance.columns * Glance.rows)).map { k in simd_distance((SIMD2(Float(k % Glance.columns), Float(k / Glance.columns)) + 0.5) / SIMD2(Float(Glance.columns), Float(Glance.rows)) * size, near) < 20 }
        let found = Self.finder.find(10, in: Self.look, near: cells).filter { $0.certainty == .sure }
        #expect(found.contains { simd_distance($0.middle, near) < 4 } && !found.contains { simd_distance($0.middle, far) < 60 })
        #expect(Self.finder.find(10, in: Self.look, near: cells.map { _ in false }).isEmpty)
    }

    @Test func allOfThemAreFound() { #expect(Self.finder.find(10, in: Self.look).count { $0.certainty == .sure } == 2) }

    /// Where a smaller piece lies, a larger one cannot lie as well, even though the smaller one does not explain all of its outline.
    @Test func smallerOnesCountAsRivals() throws {
        let narrow = Toy.part(50, 1, 4, hasStuds: true, .darkGrey), wide = Toy.part(51, 2, 4, hasStuds: true, .darkGrey), tiny = Toy.part(52, 1, 1, hasStuds: true, .darkGrey), finder = Toy.finder([narrow, wide, tiny])
        let look = Look(Toy.photo([Toy.Piece(part: narrow, color: .darkGrey, at: .zero, degrees: 20)], Self.camera), isFlash: true, camera: Self.camera), scene = look.scene
        let k = try #require(finder.parts.firstIndex { $0.id == 51 }), shape = try #require(wide.shape), pose = try #require(shape.poses.firstIndex { $0.turn.act(SIMD3(0, 0, 1)).z > 0.99 })
        // The larger one, laid over the smaller one by mistake.
        let fit = try #require(scene.fit(shape, Guess(pose: pose, angle: 20 * .pi / 180, at: scene.overhead(.zero) + scene.center, score: 0), evidence: finder.evidence(wide.color, in: look)))
        let s = Sighting(part: k, fit: fit, score: finder.score(fit, k, in: look)), rivals = finder.rivals(of: s, .along, in: look)
        #expect(rivals.first.map { finder.parts[$0.part].id } == 50 && rivals[0].score > s.score + 3, "\(rivals.map { (finder.parts[$0.part].id, $0.score) }), \(s.score)")
        // What covers little of it could just as well lie on top.
        #expect(!rivals.contains { finder.parts[$0.part].id == 52 })
    }

    /// A smaller plate would fit into a corner of a larger one that lies upside down.
    @Test func largerOnesCountOnEverySide() throws {
        let small = Toy.part(53, 2, 4, hasStuds: true, .darkGrey), large = Toy.part(54, 2, 6, hasStuds: true, .darkGrey), finder = Toy.finder([small, large])
        let look = Look(Toy.photo([Toy.Piece(part: large, color: .darkGrey, at: .zero, degrees: 20, isUpsideDown: true)], Self.camera), isFlash: true, camera: Self.camera)
        #expect(!finder.find(53, in: look).contains { $0.certainty == .sure } && finder.find(54, in: look).first?.certainty == .sure)
    }

    /// Two parts may look just the same. The one that nobody expects on the table is less likely to be what lies there.
    @Test func expectedOnesComeFirst() {
        let parts = [Toy.part(60, 2, 4, hasStuds: true, .darkGrey), Toy.part(61, 2, 4, hasStuds: true, .darkGrey)], finder = Toy.finder(parts)
        let look = Look(Toy.photo([Toy.Piece(part: parts[0], color: .darkGrey, at: .zero, degrees: 20)], Self.camera), isFlash: true, camera: Self.camera)
        func certainty(_ expected: Set<Int>?) -> Finder.Find.Certainty? { finder.find(60, in: look, expected: expected).first?.certainty }
        #expect(certainty(nil) == .maybe && certainty([60, 61]) == .maybe && certainty([60]) == .sure)
    }

    /// Little speaks for a small piece, because there is so little to see of it. Alone on the table that is enough: it cannot be a part of something
    /// larger there.
    @Test func smallOnesAreSureWhenApart() throws {
        let tiny = Toy.part(62, 1, 1, hasStuds: false, .black), wide = Toy.part(63, 2, 4, hasStuds: false, .black), finder = Toy.finder([tiny, wide]), turn = Float(20)
        func find(_ others: [Toy.Piece]) -> Finder.Find? {
            finder.find(62, in: Look(Toy.photo([Toy.Piece(part: tiny, color: .black, at: .zero, degrees: turn)] + others, Self.camera), isFlash: true, camera: Self.camera)).first
        }
        let side = 12 * SIMD2(cos(turn * .pi / 180), sin(turn * .pi / 180))
        let apart = find([]), beside = find([Toy.Piece(part: wide, color: .black, at: side, degrees: turn)])
        #expect(apart?.certainty == .sure, "\(apart.map { ($0.score, $0.chance) } as Any)")
        #expect(beside?.certainty != .sure, "\(beside.map { ($0.score, $0.chance) } as Any)")
    }

    /// Right beside a black piece there is often a narrow shadow, almost as dark as the piece. It lies apart nevertheless, but not next to something
    /// as dark that goes on.
    @Test(arguments: [(1.3, true), (6, false)] as [(Float, Bool)]) func narrowShadowsAreNothingToTouch(width: Float, isApart: Bool) throws {
        let tiny = Toy.part(62, 1, 1, hasStuds: false, .black), wide = Toy.part(63, 2, 4, hasStuds: false, .black), finder = Toy.finder([tiny, wide])
        let photo = Toy.painted(Toy.photo([Toy.Piece(part: tiny, color: .black, at: .zero, degrees: 0)], Self.camera), Self.camera) { q in q.x > 4 && q.x < 4 + width && abs(q.y) < 4 ? SIMD3(repeating: 40) : nil }
        let found = finder.find(62, in: Look(photo, isFlash: true, camera: Self.camera)).first { simd_distance($0.middle, Self.camera.center) < 6 }
        #expect((found?.certainty == .sure) == isApart, "\(found.map { ($0.score, $0.chance) } as Any)")
    }

    /// The flash mirrors itself in shiny plastic. What is an edge shows in both lights.
    @Test func reflectionsShowInOneLight() throws {
        let tile = Toy.part(64, 4, 4, hasStuds: false, .darkGrey), plain = Toy.photo([Toy.Piece(part: tile, color: .darkGrey, at: .zero, degrees: 0)], Self.camera)
        let shiny = Toy.painted(plain, Self.camera) { q in abs(q.x - 5) < 0.5 && abs(q.y) < 11 ? SIMD3(repeating: 235) : nil }
        /// The clearest lines around the reflection, and around the edge of the tile.
        func lines(_ look: Look) -> (Float, Float) {
            func most(_ x: ClosedRange<Float>) -> Float {
                let a = look.scene.overhead(SIMD3(x.lowerBound, 6, 3.2)) + look.scene.center, b = look.scene.overhead(SIMD3(x.upperBound, -6, 3.2)) + look.scene.center
                return (Int(a.y)...Int(b.y)).flatMap { y in (Int(a.x)...Int(b.x)).map { look.scene.strays[y * look.scene.width + $0] } }.max()!
            }
            return (most(3...7), most(14...18))
        }
        let alone = lines(Look(shiny, isFlash: true, camera: Self.camera)), both = lines(Look(shiny, isFlash: true, camera: Self.camera, room: Look(plain, isFlash: false, camera: Self.camera)))
        #expect(alone.0 > 0.5 && both.0 < 0.2 && both.1 > 0.5, "\(alone) and \(both)")
    }

    /// Black plastic mirrors the room, and may look much lighter than it is for that. Still it is no grey plastic, and grey is no black.
    @Test(arguments: [(0.02, true), (0.09, true), (0.15, true), (0.25, false)] as [(Float, Bool)]) func blackMirrorsTheRoom(level: Float, isBlack: Bool) throws {
        let greys = [72: (SIMD3<Float>(100, 100, 100), false), 71: (SIMD3<Float>(150, 150, 150), false)], palette = greys.merging([0: (SIMD3(27, 42, 52), false)]) { a, _ in a }
        let says = Plastic(colors: [0: 10, 72: 10, 71: 10], palette: palette, light: .room).evidence(in: TableLight()), kind = Plastic.index(SIMD3(repeating: level))
        let black = try #require(says[0])[kind], grey = try max(#require(says[72])[kind], #require(says[71])[kind])
        #expect(isBlack ? black > grey + 0.5 : grey > black + 0.5, "\(black), \(grey)")
    }

    /// Room light has a say in what the flash shows.
    @Test func bothLightsCount() throws {
        let flash = Toy.photo(Self.pieces, Self.camera), there = Toy.pixel(Self.pieces[4], Self.camera)
        func score(_ room: Photo?) throws -> Float {
            let look = Look(flash, isFlash: true, camera: Self.camera, room: room.map { Look($0, isFlash: false, camera: Self.camera) })
            return try #require(Self.finder.find(12, in: look).first { simd_distance($0.middle, there) < 4 }).score
        }
        let alone = try score(nil), agreed = try score(flash), denied = try score(Toy.photo([], Self.camera))
        #expect(denied < alone && alone < agreed, "\(denied), \(alone), \(agreed)")
    }

    /// Two tiles lie side by side. The flash does not show where one ends, but room light does.
    @Test func anEdgeInEitherLightIsAnEdge() throws {
        let one = Toy.part(40, 4, 4, hasStuds: false, .darkGrey), half = Toy.part(41, 2, 4, hasStuds: false, .darkGrey), finder = Toy.finder([one, half]), shape = try #require(half.shape)
        func look(_ pieces: [Toy.Piece], isFlash: Bool) -> Look { Look(Toy.photo(pieces, Self.camera), isFlash: isFlash, camera: Self.camera) }
        let halves = [SIMD2<Float>(-8, 0), SIMD2(8, 0)].map { Toy.Piece(part: half, color: .darkGrey, at: $0, degrees: 0) }
        let flash = look([Toy.Piece(part: one, color: .darkGrey, at: .zero, degrees: 0)], isFlash: true), room = look(halves, isFlash: false)
        let pose = shape.poses.max { $0.turn.act(SIMD3(0, 0, 1)).z < $1.turn.act(SIMD3(0, 0, 1)).z }!, place = Placement(turn: pose.turn, at: SIMD3(-8, 0, pose.height)), view = try #require(PieceView(shape, place, flash.scene.overhead))
        func goesOn(_ other: Look?) -> Float { flash.scene.traits(view, shape, place, finder.evidence(half.color, in: flash), table: finder.evidence(nil, in: flash), besides: other?.scene).values[52] }
        #expect(goesOn(nil) > 0.8 && goesOn(room) < 0.3, "\(goesOn(nil)) and \(goesOn(room))")
    }

    @Test func outlineGoesAroundThePiece() throws {
        let f = try #require(Self.finder.find(11, in: Self.look).first), line = f.outline
        // Area and middle by the shoelace formula; a plate 2 × 4 covers 512 mm².
        var area: Float = 0, middle = SIMD2<Float>.zero
        for (a, b) in zip(line, line.dropFirst() + line.prefix(1)) { let cross = a.x * b.y - b.x * a.y; area += cross / 2; middle += (a + b) * cross / 6 }
        #expect(abs(abs(area) / (512 * pow(Self.camera.focal / (Self.camera.distance - 3), 2)) - 1) < 0.08)
        #expect(simd_distance(middle / area, f.middle) < 2)
    }

    @Test func whatLiesThere() throws {
        let best = Self.finder.identify(at: Toy.pixel(Self.piece(13, 10, 5, 48), Self.camera), in: Self.look)
        #expect(best.first?.id == 13)
    }

    @Test func emptyTable() {
        let look = Look(Toy.photo([], Self.camera), isFlash: true, camera: Self.camera)
        #expect(Self.parts.allSatisfy { Self.finder.find($0.id, in: look).isEmpty })
        #expect(Self.finder.survey(Toy.photo([], Self.camera), isFlash: true) == nil)
        #expect(Self.finder.find(999, in: look).isEmpty)
    }

    /// Smooth tiles where light and dark differ `contrast` times as much as usual, and which mirror more blue than red light by `tint`.
    private static func tiles(contrast: Float, tint: Float = 0) -> Photo {
        var tiles: [Toy.Piece] = []
        for (column, color) in [Toy.Color.darkGrey, .darkTan, .darkGrey, .black, .darkGrey, .tan].enumerated() {
            let tile = Toy.part(20 + column, 2, 4, hasStuds: false, color)
            for row in 0..<3 { tiles.append(Toy.Piece(part: tile, color: color, at: SIMD2(Float(column) * 42 - 105, Float(row) * 55 - 55), degrees: Float(6 * row + column) * 31)) }
        }
        var photo = Toy.photo(tiles, camera)
        for i in photo.pixels.indices {
            var v = pow(SIMD3<Float>(Float(photo.pixels[i].x), Float(photo.pixels[i].y), Float(photo.pixels[i].z)) / 235, SIMD3(repeating: contrast))
            if v.y < 0.97 { v += SIMD3(-tint, 0, tint) }
            v = simd_clamp(v, SIMD3(repeating: 0), SIMD3(repeating: 1)) * 235
            photo.pixels[i] = SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255)
        }
        return photo
    }

    @Test(arguments: [0.7, 1, 1.35] as [Float]) func lightIsMeasured(contrast: Float) {
        let light = Self.finder.light(in: Self.tiles(contrast: contrast), isFlash: true)
        #expect(abs(light.contrast - contrast) < 0.12 && abs(light.level) < 0.12 && abs(light.haze) < 0.04, "\(light)")
        #expect(abs(Self.blueness(light)) < 0.03, "\(light)")
        // Without bricks there is nothing to go by.
        #expect(Self.finder.light(in: Toy.photo([], Self.camera), isFlash: true) == TableLight())
    }

    /// A window next to a lamp makes the bricks look bluish, although the table looks white.
    @Test func tintIsMeasured() {
        let light = Self.finder.light(in: Self.tiles(contrast: 1, tint: 0.04), isFlash: true)
        #expect(Self.blueness(light) > 0.05 && abs(light.contrast - 1) < 0.15, "\(light)")
    }

    /// How much more blue than red a grey brick shows.
    private static func blueness(_ light: TableLight) -> Float { let grey = light.look(SIMD3(repeating: 0.3)); return grey.z - grey.x }

    /// A quarter of the picture at a time, but a sudden change is noticed before all of them have had their turn.
    @Test func lightIsFollowed() throws {
        let usual = try #require(Toy.frame(Self.tiles(contrast: 1))), other = try #require(Toy.frame(Self.tiles(contrast: 0.7)))
        var meter = Self.finder.follow(LightMeter(), usual)
        let before = meter.light
        for _ in 0..<4 { meter = Self.finder.follow(meter, usual) }
        #expect(!meter.light.isNotably(differentFrom: before), "\(before) and then \(meter.light)")
        for _ in 0..<2 { meter = Self.finder.follow(meter, other) }
        #expect(meter.light.contrast < before.contrast - 0.15, "\(before) and then \(meter.light)")
        for _ in 0..<2 { meter = Self.finder.follow(meter, usual) }
        #expect(!meter.light.isNotably(differentFrom: before, by: 2), "\(before) and then \(meter.light)")
    }

    /// Noise makes areas come and go, but as long as nothing happens, nothing has to be searched again.
    @Test func lightIsSteady() throws {
        let picture = Self.tiles(contrast: 1.2)
        var meter = LightMeter(), lights: [TableLight] = []
        for seed in 1...13 {
            meter = Self.finder.follow(meter, try #require(Toy.frame(Toy.noisy(picture, seed: UInt32(seed)))))
            lights.append(meter.light)
        }
        #expect(lights.allSatisfy { !$0.isNotably(differentFrom: lights[0], by: 2) }, "\(lights)")
    }

    /// Nothing that was seen during a flash counts afterwards. What was known before does.
    @Test func lightAfterFlash() throws {
        let usual = try #require(Toy.frame(Self.tiles(contrast: 1))), flash = try #require(Toy.frame(Self.tiles(contrast: 0.7)))
        var meter = Self.finder.follow(LightMeter(), usual)
        let before = meter.light
        meter = Self.finder.follow(meter, usual)
        var spoilt = Self.finder.follow(meter, flash)
        #expect(spoilt.light.isNotably(differentFrom: before, by: 2))
        // The app does not look during a flash, and forgets what it has seen before.
        spoilt = meter
        spoilt.startAnew()
        #expect(spoilt.light == before)
        for _ in 0..<5 { spoilt = Self.finder.follow(spoilt, usual) }
        #expect(!spoilt.light.isNotably(differentFrom: before), "\(before) and then \(spoilt.light)")
    }

    /// From pieces that lie flat follows how high the camera is, whatever it was believed to be.
    @Test(arguments: [240, 300, 340, 420] as [Float]) func cameraHeight(distance: Float) throws {
        var many = Self.pieces
        for (k, p) in [SIMD2<Float>(-100, 0), SIMD2(-10, -30), SIMD2(60, 0), SIMD2(105, 65), SIMD2(-60, 20), SIMD2(70, -70), SIMD2(-100, -65)].enumerated() { many.append(Self.piece(k % 2 == 0 ? 10 : 12, p.x, p.y, Float(k) * 47)) }
        let photo = Toy.photo(many, Toy.camera(distance: distance))
        for known in [nil, Toy.camera(distance: 318), Toy.camera(distance: distance * 1.3)] {
            let c = try #require(Self.finder.survey(photo, isFlash: true, focal: 1387, known: known)?.camera)
            #expect(abs(c.distance / distance - 1) < 0.012 && c.tilt < 1, "\(c.distance) mm, \(c.tilt)°, known \(known?.distance ?? 0)")
        }
    }

    /// Smooth pieces have no studs to go by, but their real size tells how high the camera is, even if somebody has just moved it.
    @Test(arguments: [250, 390] as [Float]) func movedCameraIsNoticed(distance: Float) throws {
        var tiles: [Toy.Piece] = []
        for k in 0..<12 { tiles.append(Self.piece(k % 3 == 0 ? 17 : 14, Float(k % 4) * 52 - 78, Float(k / 4) * 44 - 44, Float(k) * 41)) }
        let now = Toy.camera(distance: distance), photo = Toy.photo(tiles, now)
        #expect(Calibration(TableScene(photo), focal: now.focal)?.isClear != true)
        for (known, isQuick) in [(nil, false), (Self.camera, false), (Self.camera, true)] as [(TableCamera?, Bool)] {
            let c = try #require(Self.finder.survey(photo, isFlash: true, focal: now.focal, known: known, isQuick: isQuick)?.camera)
            #expect(abs(c.distance / distance - 1) < 0.015 && c.tilt < 1.5, "\(c.distance) mm, \(c.tilt)°, known \(known?.distance ?? 0)")
        }
        // As long as it stands where it did, a quick check leaves everything as it is.
        #expect(Self.finder.survey(photo, isFlash: true, focal: now.focal, known: now, isQuick: true)?.camera == now)
    }

    /// If room light has just told how high the camera is, the photo with flash only has to tell it more exactly. Still, it is not believed blindly.
    @Test func trustIsChecked() throws {
        var many = Self.pieces
        for (k, p) in [SIMD2<Float>(-100, 0), SIMD2(-10, -30), SIMD2(60, 0), SIMD2(105, 65), SIMD2(-60, 20), SIMD2(70, -70), SIMD2(-100, -65)].enumerated() { many.append(Self.piece(k % 2 == 0 ? 10 : 12, p.x, p.y, Float(k) * 47)) }
        let photo = Toy.photo(many, Toy.camera(distance: 300))
        for believed in [304, 296, 360, 250] as [Float] {
            let s = try #require(Self.finder.survey(photo, isFlash: true, focal: 1387, known: Toy.camera(distance: believed), isTrusted: true, expected: Set(10...17)))
            #expect(abs(s.camera.distance / 300 - 1) < 0.012 && s.camera.tilt < 1, "\(s.camera.distance) mm, \(s.camera.tilt)°, believed \(believed)")
        }
    }

    /// Coins and buttons are no bricks, whatever their size.
    @Test func otherThingsTellNoHeight() {
        var photo = Toy.photo([], Self.camera)
        for (k, r) in [31, 44, 58, 37, 66, 51].enumerated() {
            let c = SIMD2(200 + k % 3 * 400, 250 + k / 3 * 400)
            for y in -r...r { for x in -2 * r...2 * r where 4 * y * y + x * x < 4 * r * r { photo.pixels[(c.y + y) * photo.width + c.x + x] = SIMD4(70, 72, 74, 255) } }
        }
        #expect(Self.finder.survey(photo, isFlash: true) == nil)
        #expect(Self.finder.survey(photo, isFlash: true, focal: Self.camera.focal, known: Self.camera) == Survey(camera: Self.camera, isSure: false))
        #expect(!photo.isBare && Toy.photo([], Self.camera).isBare)
    }

    /// Black bricks hardly show their studs, but have reflections all over. Some of those lie like studs by chance, which must not make the camera jump.
    @Test func cameraStaysWithoutStuds() throws {
        var chance = SystemRandom(seed: 7), tiles: [Toy.Piece] = [], circles: [SIMD2<Float>] = []
        for k in 0..<12 { tiles.append(Self.piece(k % 3 == 0 ? 17 : 14, Float(k % 4) * 62 - 95, Float(k / 4) * 33 + 15, Float(k) * 41)) }
        for _ in 0..<90 { circles.append(SIMD2<Float>(600, 690) + SIMD2<Float>(520, 130) * SIMD2<Float>(chance.next(), chance.next())) }
        let right = Self.camera.distance, focal = Self.camera.focal, photo = Toy.ringed(Toy.photo(tiles, Self.camera), at: circles, radius: 16)
        let studs = try #require(Calibration(TableScene(photo), focal: focal)), wrong = studs.camera.distance
        #expect(abs(wrong / right - 1) > 0.1 && !studs.isClear, "\(wrong) mm, \(studs.clarity)")
        let c = try #require(Self.finder.survey(photo, isFlash: true, focal: focal, known: Self.camera)?.camera)
        #expect(abs(c.distance / right - 1) < 0.012 && c.tilt < 1, "\(c.distance) mm, \(c.tilt)°")
    }
}

@Suite struct ClearTests {
    private static let camera = Toy.camera()
    private static let large = Toy.part(30, 2, 4, hasStuds: true, .clearOrange, quantity: 2), small = Toy.part(31, 1, 2, hasStuds: true, .clearOrange, quantity: 4), solid = Toy.part(32, 2, 4, hasStuds: true, .darkTan)
    private static let finder = Toy.finder([large, small, solid])

    private static func piece(_ part: Finder.Part, _ x: Float, _ y: Float, _ degrees: Float) -> Toy.Piece { Toy.Piece(part: part, color: Toy.Color(rawValue: part.color)!, at: SIMD2(x, y), degrees: degrees) }

    /// The edges further down are seen through clear plastic, and only through that.
    @Test func edgesShineThrough() throws {
        func view(_ p: Finder.Part) throws -> PieceView {
            let shape = try #require(p.shape), pose = shape.poses.max { $0.turn.act(SIMD3(0, 0, 1)).z < $1.turn.act(SIMD3(0, 0, 1)).z }!
            return try #require(PieceView(shape, Placement(turn: pose.turn, at: SIMD3(80, 40, pose.height)), Overhead(focal: Self.camera.focal, distance: Self.camera.distance)))
        }
        let clear = try view(Self.large), other = try view(Self.solid)
        #expect(clear.through.count > 50 && other.through.isEmpty, "\(clear.through.count) and \(other.through.count)")
        // They come on top of what a solid piece shows.
        #expect(clear.outline.count == other.outline.count && clear.inner.count == other.inner.count)
        #expect(clear.through.allSatisfy { p in clear.triangles[Int(p.at.y - clear.corner.y) * clear.width + Int(p.at.x - clear.corner.x)] >= 0 })
    }

    /// A small plate seems to fit in several places inside a larger one that looks the same.
    @Test func smallOnesAreNotSeenInLargerOnes() throws {
        let pieces = [Self.piece(Self.large, -60, 30, 25), Self.piece(Self.large, 50, -45, 100), Self.piece(Self.small, 60, 45, 70), Self.piece(Self.solid, -40, -50, 10)]
        let look = Look(Toy.photo(pieces, Self.camera), isFlash: true, camera: Self.camera)
        for id in [30, 31] {
            let there = pieces.filter { $0.part.id == id }.map { Toy.pixel($0, Self.camera) }, sure = Self.finder.find(id, in: look).filter { $0.certainty == .sure }
            #expect(sure.count == there.count && there.allSatisfy { p in sure.contains { simd_distance($0.middle, p) < 4 } }, "\(id) at \(there), sure \(sure.map(\.middle))")
        }
        // The larger one competes for every place inside it, but not for the place of the small one.
        let k = Self.finder.parts.firstIndex { $0.id == 31 }!, isReal = Self.finder.sightings(k, in: look).map { s in
            let q = look.scene.photoPoint(s.fit.view.middle + look.scene.center), isReal = simd_distance(q, Toy.pixel(pieces[2], Self.camera)) < 4
            #expect(Self.finder.larger(than: s, in: look).map { Self.finder.parts[$0.part].id } == (isReal ? [] : [30]), "at \(q)")
            return isReal
        }
        #expect(isReal.contains(true) && isReal.contains(false))
    }
}

@Suite struct TakingTests {
    private static let camera = Toy.camera(), size = SIMD2(Float(Toy.size.x), Float(Toy.size.y))
    /// Of these, the first one is picked up. The second one is another of the same kind.
    private static let table = [SearchTests.piece(12, -80, -20, 5), SearchTests.piece(12, 70, 40, 160), SearchTests.piece(10, 40, -55, 111), SearchTests.piece(15, -30, 50, 75)]

    private func look(_ pieces: [Toy.Piece]) -> (glance: Glance, look: Look) {
        let photo = Toy.photo(pieces, Self.camera)
        return (Glance(photo), Look(photo, isFlash: false, camera: Self.camera))
    }

    private func place(_ p: Toy.Piece, isSure: Bool = true) -> Place {
        let turn = p.degrees * .pi / 180, a = SIMD2(cos(turn), sin(turn)) * 8, b = SIMD2(-sin(turn), cos(turn)) * 12
        func share(_ d: SIMD2<Float>) -> SIMD2<Float> { var q = p; q.at += d; return Toy.pixel(q, Self.camera) / Self.size }
        return Place(isSure: isSure, outline: [share(a + b), share(b - a), share(-a - b), share(a - b)], middle: share(.zero), wasSure: isSure)
    }

    /// What is said about the first piece when the table looks like this afterwards, and these places have been found.
    private func verdict(_ after: [Toy.Piece], _ found: [Place]) -> Taking.Verdict {
        let before = look(Self.table), now = look(after)
        return Taking(of: 12, from: place(Self.table[0]), places: Self.table[0...1].map { place($0) }, before: before.glance, look: before.look).verdict(places: found, now: now.glance, look: now.look)
    }

    @Test func whatLeavesTheTableIsGone() {
        let rest = Array(Self.table[1...])
        #expect(verdict(rest, [place(rest[0])]) == .gone)
        // Somebody takes others as well, or pushes them a little.
        #expect(verdict(Array(rest[..<2]), [place(rest[0])]) == .gone)
        var pushed = rest
        pushed[0].at += SIMD2(4, 3)
        #expect(verdict(pushed, [place(pushed[0])]) == .gone)
    }

    @Test func whatIsPutBackIsNot() {
        var moved = Self.table
        moved[0].at = SIMD2(10, 0)
        moved[0].degrees = 60
        #expect(verdict(moved, [place(moved[1]), place(moved[0])]) == .back)
        #expect(verdict(Self.table, []) == .back)
        // The search is in doubt about it, or has not found it.
        #expect(verdict(moved, [place(moved[1]), place(moved[0], isSure: false)]) == .unclear)
        #expect(verdict(moved, [place(moved[1])]) == .unclear)
    }

    @Test func aMovedCameraLeavesItOpen() {
        let before = look(Self.table), photo = Toy.photo(Array(Self.table[1...]), Self.camera), other = Look(photo, isFlash: false, camera: Toy.camera(distance: 330))
        #expect(Taking(of: 12, from: place(Self.table[0]), places: [], before: before.glance, look: before.look).verdict(places: [], now: Glance(photo), look: other) == .unclear)
    }
}
