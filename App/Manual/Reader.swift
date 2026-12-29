import ManualKit
import SwiftUI

/// The open manual: which page is showing, how close, and what is under the pointer.
@Observable
final class Reader {
    /// What the pointer rests on, in coordinates of the manual's side with the origin at the top left.
    struct Hover: Equatable {
        let title: String
        let detail: String
        let rect: CGRect
    }

    enum Side { case left, right }

    let url: URL
    let pages: PageStore
    private(set) var pointer: PiecePointer?
    /// Pages whose drawings are still to be read, while the manual is in use already.
    private(set) var unread: Set<Int> = []
    /// Number of the open page, starting at 1.
    private(set) var page = 1
    /// Requests for the canvas, which owns the exact zoom and position.
    private(set) var zoomRequest = ZoomRequest()

    var hover: Hover?
    /// The edge of the page the pointer is at, where a click turns it.
    var turningSide: Side?
    /// Shows the page slider.
    var isNearBottom = false

    struct ZoomRequest: Equatable { var count = 0, factor: CGFloat = 1 }

    /// A piece that turned out to be something else, to be asked about.
    private(set) var doubt = Doubt()

    struct Doubt: Equatable { var count = 0, hit: PiecePointer.Hit? }

    /// Called when another page is open, or when its pieces have become known.
    @ObservationIgnored var onPage: () -> Void = {}

    private var choices: [Int: Int] = [:]
    private var choicesKey: String?

    init(url: URL, pages: PageStore) {
        self.url = url
        self.pages = pages
        page = min(max(1, Settings.value(Self.pageKey(url)) ?? 1), max(1, pages.pageCount))
    }

    func use(_ index: ManualIndex) {
        pointer = PiecePointer(index: index)
        choicesKey = "Choices \(index.source) \(index.version)"
        let saved: [String: Int] = Settings.value(choicesKey!) ?? [:]
        choices = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in Int(k).map { ($0, v) } })
        onPage()
    }

    #if RELEASE
    /// The drawings of more pages have been read. Everything else stays as it is.
    func add(_ stage: ManualImporter.Reading) {
        pointer = PiecePointer(index: stage.index)
        unread = stage.unread
    }
    #endif

    // MARK: Pages

    func turn(by n: Int) { show(page: page + n) }

    func show(page number: Int) {
        let next = min(max(1, number), max(1, pages.pageCount))
        guard next != page else { return }
        page = next
        hover = nil
        Settings.set(page, for: Self.pageKey(url))
        onPage()
    }

    func goToFirstStep() { if let p = firstBuildPage { show(page: p) } }
    func goToPartsList() { if let p = partsListPage { show(page: p) } }

    var firstBuildPage: Int? { pointer.flatMap { unread.union($0.index.pages.filter { !$0.value.drawings.isEmpty }.keys).min() } }
    var partsListPage: Int? { pointer?.index.pages.filter { $0.value.spots.contains { $0.step == nil } }.keys.min() }

    /// What the steps on the open page take; nothing until the pieces of the manual are known.
    var needs: [ManualIndex.Need]? { pointer?.index.needs(ofPage: page) }
    /// Everything in the bags that these steps belong to, if the manual numbers its bags.
    var openBags: Set<Int>? { pointer?.index.openBags(atPage: page) }

    /// "Steps 62–64", or the page number where nothing is built.
    func title(ofPage number: Int) -> String {
        let page = pointer?.index.pages[number], steps = unread.contains(number) ? page?.spots.compactMap(\.step) ?? [] : page?.drawings.map(\.step) ?? []
        guard let low = steps.min(), let high = steps.max(), low > 0 else { return "Page \(number)" }
        return low == high ? "Step \(low)" : "Steps \(low)–\(high)"
    }

    /// Zero fits the page to the window.
    func zoom(by factor: CGFloat) { zoomRequest = ZoomRequest(count: zoomRequest.count + 1, factor: factor) }

    // MARK: Pieces

    /// The element a hit stands for, if that is settled: recognised beyond doubt, or answered by the user before.
    func element(of hit: PiecePointer.Hit) -> ManualIndex.Element? {
        guard let index = pointer?.index else { return nil }
        if let id = hit.identity, let answer = choices[id], index.elements.indices.contains(answer) { return index.elements[answer] }
        return hit.isCertain ? hit.candidates.first.map { index.elements[$0] } : nil
    }

    func ask(about hit: PiecePointer.Hit) { doubt = Doubt(count: doubt.count + 1, hit: hit) }

    /// Remembers which part a piece is, for all drawings that show it.
    func remember(_ element: ManualIndex.Element, for hit: PiecePointer.Hit) {
        guard let id = hit.identity, let choicesKey else { return }
        choices[id] = element.id
        Settings.set(Dictionary(uniqueKeysWithValues: choices.map { ("\($0.key)", $0.value) }), for: choicesKey)
    }

    /// Whatever a piece may be, best first; only one part if that is settled.
    func targets(for hit: PiecePointer.Hit) -> [PieceTarget] {
        guard let index = pointer?.index else { return [] }
        return (element(of: hit).map { [$0] } ?? hit.candidates.map { index.elements[$0] }).map { target($0, from: hit) }
    }

    func target(_ element: ManualIndex.Element, from hit: PiecePointer.Hit) -> PieceTarget {
        let needed = hit.step.flatMap { step in
            pointer?.index.pages.values.lazy.flatMap(\.spots).filter { $0.step == step && $0.element == element.id }.map(\.quantity).reduce(0, +)
        }
        return PieceTarget(element: element, hit: hit, step: hit.step, quantityInStep: needed.flatMap { $0 > 0 ? $0 : nil }, outline: pointer?.silhouette(of: element.id) ?? CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 1), transform: nil))
    }

    private static func pageKey(_ url: URL) -> String { "Page \(url.lastPathComponent)" }
}
