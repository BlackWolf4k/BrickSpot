import ManualKit
import SwiftUI

/// The open manual: which pages are showing, how close, and what is under the pointer.
@Observable
final class Reader {
    /// What the pointer rests on, in window coordinates with the origin at the top left.
    struct Hover: Equatable {
        let title: String
        let detail: String
        let rect: CGRect
    }

    enum Side { case left, right }

    let url: URL
    let pages: PageStore
    let layout: BookLayout
    private(set) var pointer: PiecePointer?
    private(set) var spread = 0
    /// Requests for the canvas, which owns the exact zoom and position.
    private(set) var zoomRequest = ZoomRequest()

    var hover: Hover?
    /// The window edge the pointer is at, where a click turns the page.
    var turningSide: Side?
    /// Shows the page slider.
    var isNearBottom = false

    struct ZoomRequest: Equatable { var count = 0, factor: CGFloat = 1 }

    /// A piece that turned out to be something else, to be asked about once the manual is back in front.
    private(set) var doubt = Doubt()

    struct Doubt: Equatable { var count = 0, hit: PiecePointer.Hit? }

    private var choices: [Int: Int] = [:]
    private var choicesKey: String?

    init(url: URL, pages: PageStore) {
        self.url = url
        self.pages = pages
        layout = BookLayout(pageCount: pages.pageCount)
        spread = layout.spreadNumber(ofPage: Settings.value(Self.pageKey(url)) ?? 1)
    }

    func use(_ index: ManualIndex) {
        pointer = PiecePointer(index: index)
        choicesKey = "Choices \(index.source) \(index.version)"
        let saved: [String: Int] = Settings.value(choicesKey!) ?? [:]
        choices = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in Int(k).map { ($0, v) } })
    }

    // MARK: Pages

    func turn(by n: Int) { show(spread + n) }

    func show(_ number: Int) {
        let next = min(max(0, number), layout.spreadCount - 1)
        guard next != spread else { return }
        spread = next
        hover = nil
        if let page = layout.spread(next).pages.first { Settings.set(page, for: Self.pageKey(url)) }
    }

    func goToFirstStep() { if let p = firstBuildPage { show(layout.spreadNumber(ofPage: p)) } }
    func goToPartsList() { if let p = partsListPage { show(layout.spreadNumber(ofPage: p)) } }

    var firstBuildPage: Int? { pointer?.index.pages.filter { !$0.value.drawings.isEmpty }.keys.min() }
    var partsListPage: Int? { pointer?.index.pages.filter { $0.value.spots.contains { $0.step == nil } }.keys.min() }

    /// "Steps 62–64" for the pages of a spread, or the page numbers where nothing is built.
    func title(ofSpread n: Int) -> String {
        let numbers = layout.spread(n).pages
        let steps = numbers.flatMap { pointer?.index.pages[$0]?.drawings.map(\.step) ?? [] }
        if let low = steps.min(), let high = steps.max(), low > 0 { return low == high ? "Step \(low)" : "Steps \(low)–\(high)" }
        return numbers.count == 2 ? "Pages \(numbers[0])–\(numbers[1])" : "Page \(numbers.first ?? 1)"
    }

    /// Zero fits the pages to the window.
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

    func target(_ element: ManualIndex.Element, from hit: PiecePointer.Hit) -> PieceTarget {
        let needed = hit.step.flatMap { step in
            pointer?.index.pages.values.lazy.flatMap(\.spots).filter { $0.step == step && $0.element == element.id }.map(\.quantity).reduce(0, +)
        }
        return PieceTarget(element: element, hit: hit, step: hit.step, quantityInStep: needed.flatMap { $0 > 0 ? $0 : nil }, outline: pointer?.silhouette(of: element.id) ?? CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 1), transform: nil))
    }

    private static func pageKey(_ url: URL) -> String { "Page \(url.lastPathComponent)" }
}
