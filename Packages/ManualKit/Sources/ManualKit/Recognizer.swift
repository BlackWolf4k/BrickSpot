import BrickParts
import Foundation

/// Everything that recognising pieces needs, prepared from what the manual says in print.
struct Recognizer: Sendable {
    /// Pictures of parts are read at twice the resolution of the drawings.
    static let pictureResolution: Float = 2

    let structure: ManualStructure
    /// The sharpest picture of every part: the first one in a parts box, or the one in the parts list.
    let pictures: [PartPicture]
    let models: [PartModel]
    let chooser: PartChooser
    let solver: SceneSolver

    /// With a part library, shapes are exact; without one, they are read from the pictures as far as possible.
    init(_ structure: ManualStructure, library: PartLibrary? = nil) {
        self.structure = structure
        var best: [Int: PartPicture] = [:]
        for p in structure.parts { if let m = p.match, best[m.entry] == nil { best[m.entry] = p.part.picture } }
        let pictures = structure.inventory.indices.map { best[$0] ?? structure.inventory[$0].picture }
        let numbers = structure.inventory.map { $0.elementID ?? "" }
        let models = Parallel.map(pictures.count) { i in
            var m = PartModel(picture: pictures[i], resolution: Self.pictureResolution)
            if let library, let e = library.element(numbers[i]) { m.mesh = library.mesh(e.file); m.name = library.name(of: e.file); m.isClear = library.palette[e.color]?.isClear ?? false }
            return m
        }
        self.pictures = pictures
        self.models = models
        chooser = PartChooser(models: models, needs: structure.needs)
        let store = StencilStore(parts: models.indices.map { .init(picture: pictures[$0], solid: models[$0].solid, mesh: models[$0].mesh, isClear: models[$0].isClear) }, resolution: Self.pictureResolution, scale: View.drawingScale)
        let k = View.drawingScale / Self.pictureResolution
        solver = SceneSolver(store: store, isKnown: models.map(\.hasKnownBody), pictureArea: pictures.map { Float($0.mask.lazy.filter { $0 }.count) * k * k })
    }

    func indexer() -> DrawingIndexer { DrawingIndexer(chooser: chooser, solver: solver, scale: View.drawingScale) }
}
