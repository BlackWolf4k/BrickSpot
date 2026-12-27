import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

@Suite struct BodyTests {
    @Test(arguments: [(4, 2, 1, true, "plate 2 × 4"), (2, 1, 3, true, "brick 1 × 2"), (6, 1, 1, false, "tile 1 × 6"), (3, 2, 3, true, "brick 2 × 3"), (2, 2, 1, true, "plate 2 × 2")])
    func pictureTurnsIntoBody(l: Int, w: Int, plates: Int, studs: Bool, name: String) throws {
        let model = PartModel(picture: Toy.partPicture(Toy.box(l, w, plates: plates, studs: studs), Toy.grey), resolution: Recognizer.pictureResolution)
        let body = try #require(model.solid)
        #expect(model.hasKnownBody)
        #expect(abs(body.size.x - Float(l) * 8) < 1.2 && abs(body.size.y - Float(w) * 8) < 1.2 && abs(body.size.z - Float(plates) * 3.2) < 0.8, "\(body.size)")
        #expect(body.studs.count == (studs ? l * w : 0))
        #expect(PartName.shapeName(body) == name)
    }

    @Test func namesFollowTheOutline() {
        func flat(_ l: Int, _ w: Int, _ inside: (Float, Float) -> Bool) -> PartSolid {
            let box = Toy.box(l, w, plates: 1, studs: false), p = box.profile
            var body = PartSolid(axis: 2, length: box.length, profile: .init(width: p.width, height: p.height, cells: (0..<p.cells.count).map { inside((Float($0 % p.width) + 0.5) / Float(p.width), (Float($0 / p.width) + 0.5) / Float(p.height)) }))
            body.misfit = 0
            return body
        }
        #expect(PartName.shapeName(flat(2, 2) { x, y in (x - 0.5) * (x - 0.5) + (y - 0.5) * (y - 0.5) < 0.25 }) == "round tile 2 × 2")
        #expect(PartName.shapeName(flat(2, 2) { x, y in x < 0.5 || y < 0.5 }) == "corner tile 2 × 2")
        #expect(PartName.shapeName(flat(4, 2) { x, y in x + y < 1.4 }) == "angled tile 2 × 4")
    }

    @Test func coloursHavePlainNames() {
        #expect(PartName.colorName(RGB(44, 44, 44)) == "Black")
        #expect(PartName.colorName(RGB(114, 117, 118)) == "Dark grey")
        #expect(PartName.colorName(RGB(202, 6, 8)) == "Red")
        #expect(PartName.colorName(RGB(168, 120, 84)) == "Light brown")
    }

    @Test func rotationsAreAllDifferentTurns() {
        #expect(Rotation.all.count == 24 && Set(Rotation.all).count == 24)
        #expect(Rotation.all.filter(\.isUpright).count == 4)
        #expect(Rotation.all[0] == .none || Rotation.all[0].isUpright)
    }
}

@Suite struct DrawingTests {
    static let camera = Camera(scale: View.drawingScale, mirrored: false)
    static let base = Toy.Brick(body: Toy.box(6, 4, plates: 1), color: Toy.grey)

    static func analysis(_ p: Toy.Picture, step: Int = 1) -> DrawingAnalysis { DrawingAnalysis(Toy.drawing(p, step: step, order: 0), scale: View.drawingScale) }

    @Test func facesAreFoundBetweenLines() {
        let picture = Toy.draw([.init(body: Toy.box(2, 1, plates: 3, studs: false), color: Toy.tan)], camera: Self.camera)
        let a = Self.analysis(picture)
        let large = a.faces.faces.filter { $0.area > 100 }
        #expect(large.count == 3)
        #expect(a.groups.count == 1, "top, left and right side of a brick are one piece")
    }

    /// A model that has grown and lies somewhere else on the page.
    @Test(arguments: [Float(1), 1.08]) func earlierDrawingIsFoundInLaterOne(zoom: Float) throws {
        let more = Toy.Brick(body: Toy.box(2, 2, plates: 3), color: Toy.tan, at: SIMD3(24, 8, 3.2), isNew: true)
        let before = Toy.draw([.init(body: Toy.box(12, 4, plates: 1), color: Toy.grey), .init(body: Toy.box(2, 4, plates: 3), color: Toy.tan, at: SIMD3(72, 0, 3.2))], camera: Self.camera)
        let after = Toy.draw([.init(body: Toy.box(12, 4, plates: 1), color: Toy.grey), .init(body: Toy.box(2, 4, plates: 3), color: Toy.tan, at: SIMD3(72, 0, 3.2)), more],
                             camera: Camera(scale: View.drawingScale * zoom, mirrored: false), margin: 40)
        let early = EarlierDrawing(Self.analysis(before)).plate, late = EarlierDrawing(Self.analysis(after)).plate
        let found = try #require(zoom == 1 ? Aligner.align(early, in: late) : Aligner.alignZoomed(early, in: late))
        #expect(abs(found.zoom - zoom) < 0.02)
        for corner in [SIMD3<Float>(4, 4, 3.2), SIMD3(92, 28, 3.2)] {
            let from = before.pixel(corner), to = after.pixel(corner), reached = found.target(from.x, from.y)
            #expect(abs(reached.x - to.x) <= 2 && abs(reached.y - to.y) <= 2, "\(reached) instead of \(to)")
        }
    }

    /// Parts made of plain bodies, and everything needed to follow drawings of them.
    struct Kit {
        let bodies: [PartSolid], colors: [RGB]

        func brick(_ entry: Int, _ at: SIMD3<Float>, isNew: Bool = false) -> Toy.Brick { .init(body: bodies[entry], color: colors[entry], at: at, isNew: isNew) }

        /// `needs` lists the parts box of every step.
        func index(_ drawings: [Drawing], needs: [Int: [(entry: Int, quantity: Int)]]) throws -> [IndexedDrawing] {
            let pictures = zip(bodies, colors).map { Toy.partPicture($0, $1) }, models = pictures.map { PartModel(picture: $0, resolution: Recognizer.pictureResolution) }
            let k = View.drawingScale / Recognizer.pictureResolution
            let store = StencilStore(parts: models.indices.map { .init(picture: pictures[$0], solid: models[$0].solid) }, resolution: Recognizer.pictureResolution, scale: View.drawingScale)
            let solver = SceneSolver(store: store, isKnown: models.map(\.hasKnownBody), pictureArea: pictures.map { Float($0.mask.filter { $0 }.count) * k * k })
            var out: [IndexedDrawing] = []
            try DrawingIndexer(chooser: PartChooser(models: models, needs: needs), solver: solver, scale: View.drawingScale).run(drawings) { out.append($0.indexed) }
            return out
        }
    }

    private static func piece(_ r: IndexedDrawing, _ picture: Toy.Picture, at p: SIMD3<Float>) -> PieceRecord? {
        let q = picture.pixel(p), i = q.y * picture.bitmap.width + q.x
        return r.pieceOfPixel[i] >= 0 ? r.pieces[Int(r.pieceOfPixel[i])] : nil
    }

    /// Three steps: a plate, then two bricks of one colour, then a tile that covers one of them. Only what a step adds can be picked in it.
    @Test func everyStepOffersItsOwnPieces() throws {
        let kit = Kit(bodies: [Toy.box(6, 4, plates: 1), Toy.box(2, 2, plates: 3), Toy.box(1, 2, plates: 3), Toy.box(2, 2, plates: 1, studs: false)], colors: [Toy.grey, Toy.tan, Toy.tan, Toy.grey])
        let plate = SIMD3<Float>(0, 0, 0), square = SIMD3<Float>(8, 8, 3.2), narrow = SIMD3<Float>(32, 8, 3.2), lid = SIMD3<Float>(8, 8, 12.8)
        let steps = [Toy.draw([kit.brick(0, plate)], camera: Self.camera),
                     Toy.draw([kit.brick(0, plate), kit.brick(2, narrow, isNew: true), kit.brick(1, square, isNew: true)], camera: Self.camera, margin: 30),
                     Toy.draw([kit.brick(0, plate), kit.brick(2, narrow), kit.brick(1, square), kit.brick(3, lid, isNew: true)], camera: Self.camera, margin: 22)]
        let found = try kit.index(steps.enumerated().map { Toy.drawing($1, step: $0 + 1, order: $0) }, needs: [1: [(0, 1)], 2: [(1, 1), (2, 1)], 3: [(3, 1)]])
        #expect(found.count == 3)
        // Points on sides that nothing covers later on.
        let onPlate = SIMD3<Float>(24, 0, 1.6), onSquare = square + SIMD3(8, 0, 5), onNarrow = narrow + SIMD3(4, 0, 5), onLid = lid + SIMD3(8, 8, 3.2)
        func at(_ step: Int, _ p: SIMD3<Float>) -> PieceRecord? { Self.piece(found[step], steps[step], at: p) }
        let first = try #require(at(0, onPlate))
        #expect(first.candidates == [0] && first.isCertain)
        #expect(found[0].pieceOfPixel[0] == -1, "paper is no piece")

        let wide = try #require(at(1, onSquare)), slim = try #require(at(1, onNarrow))
        #expect(wide.origin != slim.origin)
        #expect(wide.candidates.first == 1 && slim.candidates.first == 2, "bricks of one colour are told apart by their outline")
        #expect(at(1, onPlate) == nil, "the plate belongs to the step before")

        let top = try #require(at(2, onLid))
        #expect(top.candidates == [3] && top.isCertain)
        #expect(at(2, onPlate) == nil && at(2, onSquare) == nil && at(2, onNarrow) == nil)
        #expect(found[2].pieces.count == 1)
    }

    /// A step with a picture for each of its bricks: the first one stays pickable in the second picture and is still the same piece.
    @Test func piecesStayPickableWithinTheirStep() throws {
        let kit = Kit(bodies: [Toy.box(6, 4, plates: 1), Toy.box(2, 2, plates: 3), Toy.box(1, 2, plates: 3)], colors: [Toy.grey, Toy.tan, Toy.tan])
        let plate = SIMD3<Float>(0, 0, 0), square = SIMD3<Float>(8, 8, 3.2), narrow = SIMD3<Float>(32, 8, 3.2)
        let pictures = [Toy.draw([kit.brick(0, plate)], camera: Self.camera), Toy.draw([kit.brick(0, plate), kit.brick(2, narrow, isNew: true)], camera: Self.camera),
                        Toy.draw([kit.brick(0, plate), kit.brick(2, narrow), kit.brick(1, square, isNew: true)], camera: Self.camera, margin: 25)]
        let drawings = [Toy.drawing(pictures[0], step: 1, order: 0), Toy.drawing(pictures[1], step: 2, order: 1, part: 1), Toy.drawing(pictures[2], step: 2, order: 2)]
        let found = try kit.index(drawings, needs: [1: [(0, 1)], 2: [(1, 1), (2, 1)]]), onNarrow = narrow + SIMD3(4, 0, 5)
        let before = try #require(Self.piece(found[1], pictures[1], at: onNarrow)), after = try #require(Self.piece(found[2], pictures[2], at: onNarrow))
        #expect(before.candidates.first == 2 && after.origin == before.origin)
        #expect(Self.piece(found[2], pictures[2], at: square + SIMD3(8, 0, 5))?.candidates.first == 1)
        #expect(found[2].pieces.count == 2, "the plate is older")
    }

    /// Tiles of a floor touch without any change of colour; only a thin line separates them, a light one on black plastic.
    @Test(arguments: [Toy.grey, Toy.black]) func neighboursOfOneColourAreSeparatePieces(color: RGB) throws {
        let kit = Kit(bodies: [Toy.box(8, 4, plates: 1), Toy.box(4, 2, plates: 1, studs: false), Toy.box(2, 2, plates: 1, studs: false)], colors: [Toy.tan, color, color])
        let places = [SIMD3<Float>(32, 16, 3.2), SIMD3(0, 16, 3.2), SIMD3(32, 0, 3.2), SIMD3(0, 0, 3.2)]
        let before = Toy.draw([kit.brick(0, .zero)], camera: Self.camera), after = Toy.draw([kit.brick(0, .zero)] + places.map { kit.brick(1, $0, isNew: true) }, camera: Self.camera)
        let found = try kit.index([Toy.drawing(before, step: 1, order: 0), Toy.drawing(after, step: 2, order: 1)], needs: [1: [(0, 1)], 2: [(1, 4), (2, 1)]])
        let pieces = places.map { Self.piece(found[1], after, at: $0 + SIMD3(16, 8, 3.2)) }
        #expect(pieces.allSatisfy { $0?.candidates.first == 1 }, "\(pieces.map { $0?.candidates ?? [] }) of \(found[1].pieces.map { "\($0.candidates) \($0.basis)" }) areas \(found[1].areas)")
        #expect(Set(pieces.compactMap { $0?.origin }).count == 4)
    }

    /// More bricks of a kind than the parts box holds: the box is right.
    @Test func noStepShowsMoreThanItsPartsBox() throws {
        let kit = Kit(bodies: [Toy.box(8, 2, plates: 1), Toy.box(1, 2, plates: 3)], colors: [Toy.grey, Toy.tan])
        let places = [SIMD3<Float>(48, 0, 3.2), SIMD3(24, 0, 3.2), SIMD3(0, 0, 3.2)]
        let before = Toy.draw([kit.brick(0, .zero)], camera: Self.camera), after = Toy.draw([kit.brick(0, .zero)] + places.map { kit.brick(1, $0, isNew: true) }, camera: Self.camera)
        let found = try kit.index([Toy.drawing(before, step: 1, order: 0), Toy.drawing(after, step: 2, order: 1)], needs: [1: [(0, 1)], 2: [(1, 2)]])
        #expect(found[1].pieces.filter { $0.candidates.first == 1 }.count == 2)
    }
}
