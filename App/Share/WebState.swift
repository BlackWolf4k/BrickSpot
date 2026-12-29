#if os(macOS) && !RELEASE
import CoreGraphics
import ManualKit
import PieceFinder

/// Everything that a browser shows, except for the pictures themselves.
struct WebState: Encodable, Equatable {
    /// Nothing while no manual is open.
    var manual: Manual?
    /// Until the pieces of a new manual are known.
    var reading: Reading?
    var camera: Camera
    var lights: [Light] = []
    var card = Card()
    /// Only while calibrating.
    var marks: Marks?

    struct Manual: Encodable, Equatable {
        /// Tells apart what was painted for different manuals.
        let id: String
        let page: Int, pages: Int, title: String
        /// In the points of a page.
        let width: Double, height: Double
        /// Outline of the piece that stays lit.
        let kept: String?
        /// Where the first step and the list of all parts are.
        let firstStep: Int?, partsList: Int?
    }

    struct Reading: Encodable, Equatable { let share: Double, detail: String }

    struct Camera: Encodable, Equatable {
        struct Source: Encodable, Equatable { let id: String, name: String, hint: String, isChosen: Bool }
        let state: String, name: String
        /// Width of the picture for a height of 1, before it is turned to the right so many times.
        let proportion: Double, turns: Int
        let words: Words?
        let sources: [Source]
        /// "Sample 3 of 14"
        let sample: String?
        let hasFlash: Bool, usesFlash: Bool, isSearching: Bool
    }

    struct Words: Encodable, Equatable {
        let kind: StatusWords.Kind, symbol: String, text: String, note: String
        init(_ w: StatusWords) { kind = w.kind; symbol = w.symbol; text = w.text; note = w.note }
    }

    struct Light: Encodable, Equatable {
        let id: Int, isSure: Bool, state: String
        /// Shares of the picture before it is turned: x and y in turn.
        let outline: [Double], middle: [Double]
    }

    /// A part as drawn in the manual.
    struct Part: Encodable, Equatable {
        let id: Int, name: String
        /// In the unit square.
        var outline: String?
    }

    /// What stands next to the live picture.
    struct Card: Encodable, Equatable {
        var title = "", detail = ""
        /// The piece that is lit up. If it may be one of several, they come second.
        var part: Part?, others: [Part] = [], othersTitle = ""
        var words: Words?, hint: String?
        /// Whether the user may say that the piece in the manual is another one, or that a wrong one was taken from the table.
        var canCorrect = false, canUndo = false
    }

    struct Marks: Encodable, Equatable {
        struct Note: Encodable, Equatable { let kind: String, x: Double, y: Double }
        let count: Int, saving: String, canSave: Bool, note: Note?
    }
}

extension WebState {
    init(_ model: AppModel) {
        let spotter = model.spotter, link = spotter.camera
        camera = Camera(state: "\(link.state)", name: link.sources.chosen?.name ?? "Choose a camera", proportion: Self.short(link.proportion), turns: link.turns, words: spotter.cameraWords.map(Words.init),
                        sources: link.sources.all.map { .init(id: $0.id, name: $0.name, hint: $0.hint, isChosen: $0 == link.sources.chosen) },
                        sample: link.sample.map { "Sample \($0.number) of \($0.count)" }, hasFlash: link.feed?.hasFlash == true, usesFlash: spotter.usesFlash, isSearching: link.state == .live && spotter.phase.isSearching)
        lights = spotter.lights.map { l in Light(id: l.id, isSure: l.isSure, state: "\(l.state)", outline: l.outline.flatMap { [Self.short($0.x), Self.short($0.y)] }, middle: [Self.short(l.middle.x), Self.short(l.middle.y)]) }
        if let job = model.job { reading = Reading(share: Self.short(job.fraction), detail: job.detail) }
        if spotter.isCalibrating {
            marks = Marks(count: spotter.markCount, saving: "\(spotter.saving)", canSave: spotter.canSave, note: spotter.note.map { .init(kind: $0.kind.rawValue, x: Self.short($0.place.x), y: Self.short($0.place.y)) })
        }
        guard let reader = model.reader else { return }
        let size = reader.pages.pageSize, kept = model.target.flatMap { $0.hit.page == reader.page ? $0.hit : nil }
        manual = Manual(id: reader.webID, page: reader.page, pages: reader.pages.pageCount, title: reader.title(ofPage: reader.page), width: size.width, height: size.height,
                        kept: kept.flatMap { reader.webOutline(of: $0) }, firstStep: reader.firstBuildPage, partsList: reader.partsListPage)
        card = Card(model, reader)
    }

    /// Four digits are plenty for a share of a picture.
    private static func short(_ x: some BinaryFloatingPoint) -> Double { (Double(x) * 10_000).rounded() / 10_000 }
}

extension WebState.Card {
    /// Says the same as `TableCard`.
    init(_ model: AppModel, _ reader: Reader) {
        let spotter = model.spotter, isPicked = model.pointed.isEmpty, targets = isPicked ? [model.target].compactMap(\.self) : model.pointed, elements = reader.pointer?.index.elements ?? []
        func part(_ e: ManualIndex.Element) -> WebState.Part { WebState.Part(id: e.id, name: e.name) }
        guard let target = targets.first else {
            title = Wording.fingers.invitation(isReady: reader.pointer != nil)
            words = reader.pointer == nil ? nil : spotter.pageWords.map(WebState.Words.init)
            return
        }
        guard targets.count == 1 else {
            title = "One of \(targets.count) pieces"
            detail = "Tap it to say which one it is."
            words = spotter.words(needed: 1).map(WebState.Words.init)
            others = targets.prefix(4).map { part($0.element) }
            othersTitle = "It may be:"
            return
        }
        let needed = target.quantityInStep ?? 1, status = spotter.words(needed: needed)
        title = target.element.name
        detail = target.need + " · " + target.total
        self.part = WebState.Part(id: target.element.id, name: target.element.name, outline: target.outline.svg(digits: 4))
        words = status.map(WebState.Words.init)
        hint = spotter.hint(needed: needed, isPicked: isPicked, .fingers)
        canCorrect = isPicked && target.hit.identity != nil
        canUndo = isPicked && status?.isComplete == true
        others = spotter.rivals.compactMap { id in elements.first { $0.id == id } }.map(part)
        othersTitle = "Looks just like:"
    }
}

extension Reader {
    var webID: String { "\(url.lastPathComponent) \(pages.pageCount)" }

    /// From the points of the browser's page, which count from the top left, to those of the PDF.
    private func way(_ page: Int) -> CGAffineTransform {
        let box = pages.box(of: page)
        return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: box.minX, ty: box.minY + pages.pageSize.height)
    }

    func hit(webPoint p: CGPoint, slack: CGFloat) -> PiecePointer.Hit? { pointer?.hit(at: p.applying(way(page)), page: page, slack: slack) }

    func webOutline(of hit: PiecePointer.Hit) -> String? {
        var back = way(hit.page).inverted()
        return pointer?.outline(of: hit).copy(using: &back)?.svg(digits: 2)
    }
}

extension CGPath {
    /// As a browser wants it.
    func svg(digits: Int) -> String {
        var out = ""
        func add(_ letter: String, _ points: [CGPoint]) { out += letter + points.map { "\(Self.short($0.x, digits)) \(Self.short($0.y, digits))" }.joined(separator: " ") }
        applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: add("M", [p[0]])
            case .addLineToPoint: add("L", [p[0]])
            case .addQuadCurveToPoint: add("Q", [p[0], p[1]])
            case .addCurveToPoint: add("C", [p[0], p[1], p[2]])
            case .closeSubpath: out += "Z"
            @unknown default: break
            }
        }
        return out
    }

    private static func short(_ x: CGFloat, _ digits: Int) -> String {
        let k = pow(10, Double(digits)), v = (Double(x) * k).rounded() / k
        return v == v.rounded() ? "\(Int(v))" : "\(v)"
    }
}
#endif
