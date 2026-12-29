import CoreGraphics
import Foundation

/// The area of a page that belongs to one building step.
struct StepZone: Sendable {
    let step: Int
    let page: Int
    let rect: CGRect
}

/// Finds the main step numbers and which part of each page belongs to them.
struct StepReader: Sendable {
    struct Page: Sendable {
        let number: Int
        let bounds: CGRect
        let tokens: [TextToken]
        /// X positions of the vertical lines that split the page into columns.
        let separators: [CGFloat]
        let parts: [LabeledPart]
    }

    /// Font size of the main step numbers in this manual.
    let numberSize: CGFloat
    private(set) var zones: [Int: [StepZone]] = [:]
    /// Step of each labelled part, keyed by page then index into `Page.parts`.
    private(set) var stepOfPart: [Int: [Int]] = [:]
    private(set) var stepNumbers: [Int] = []
    /// The first step of every numbered bag of parts, in the order they are opened; empty if the manual does not show their numbers.
    private(set) var bags: [Int] = []
    /// Pages that show building steps; everything before and after is story, tips and advertising.
    private(set) var buildPages: ClosedRange<Int>?
    /// Places marked "1:1", where a picture repeats the model at life size to lay it on.
    private(set) var lifeSize: [Int: [CGPoint]] = [:]
    /// Numbers of the smaller steps inside a main step, per page.
    private(set) var partialNumbers: [Int: [TextToken]] = [:]

    static func separators(on page: ScannedPage) -> [CGFloat] {
        let found = page.shapes.filter { $0.isWhite && $0.bounds.width < 3 && $0.bounds.height > page.bounds.height * 0.35 }.map(\.bounds.midX).sorted()
        return found.reduce(into: []) { if let last = $0.last, $1 - last < 6 { return }; $0.append($1) }
    }

    init(pages: [Page]) {
        numberSize = Self.stepNumberSize(pages)
        var current = 0
        for page in pages {
            let edges = [page.bounds.minX - 1] + page.separators + [page.bounds.maxX + 1]
            func column(_ x: CGFloat) -> Int { max(0, (edges.firstIndex { $0 > x } ?? edges.count) - 1) }
            let printed = page.tokens.compactMap { t in t.integer.flatMap { abs(t.fontSize - numberSize) < 0.6 ? (step: $0, rect: t.rect, column: column(t.rect.midX)) : nil } }
                .sorted { ($0.column, -$0.rect.midY) < ($1.column, -$1.rect.midY) }
            // Step numbers only ever count up, which weeds out stray big digits.
            var numbers: [(step: Int, rect: CGRect, column: Int)] = []
            for n in printed where n.step > (numbers.last?.step ?? current) && n.step <= (numbers.last?.step ?? current) + 4 { numbers.append(n) }

            // The number of a bag is much larger, and its steps are printed below it, to the right of it or on the next page.
            if let bag = page.tokens.first(where: { $0.integer == bags.count + 1 && $0.fontSize > numberSize * 1.5 }) {
                bags.append(numbers.first { $0.rect.minX > bag.rect.maxX || $0.rect.maxY < bag.rect.minY }?.step ?? (numbers.last?.step ?? current) + 1)
            }

            var assigned = [Int](repeating: current, count: page.parts.count)
            var tops: [CGFloat] = numbers.map { $0.rect.maxY + 6 }
            for (k, part) in page.parts.enumerated() {
                let c = column(part.rect.midX)
                // A parts box stands above its step number.
                if let n = numbers.indices.filter({ numbers[$0].column == c && numbers[$0].rect.midY < part.labelRect.midY }).max(by: { numbers[$0].rect.midY < numbers[$1].rect.midY }) {
                    assigned[k] = numbers[n].step
                    tops[n] = max(tops[n], part.rect.maxY + 8)
                } else if let n = numbers.indices.filter({ numbers[$0].column == c }).min(by: { numbers[$0].rect.midY < numbers[$1].rect.midY }) {
                    assigned[k] = numbers[n].step
                } else if let last = numbers.last(where: { $0.column < c }) {
                    assigned[k] = last.step
                }
            }
            stepOfPart[page.number] = assigned

            var pageZones: [StepZone] = []
            for c in 0..<(edges.count - 1) {
                let x0 = edges[c], x1 = edges[c + 1]
                var ceiling = page.bounds.maxY + 1
                for n in numbers.indices where numbers[n].column == c {
                    var top = tops[n]
                    if ceiling > page.bounds.maxY, page.bounds.maxY - top < page.bounds.height * 0.2 { top = ceiling }
                    if ceiling > top { pageZones.append(StepZone(step: current, page: page.number, rect: CGRect(x: x0, y: top, width: x1 - x0, height: ceiling - top))) }
                    ceiling = top
                    current = numbers[n].step
                }
                pageZones.append(StepZone(step: current, page: page.number, rect: CGRect(x: x0, y: page.bounds.minY - 1, width: x1 - x0, height: ceiling - page.bounds.minY + 1)))
            }
            zones[page.number] = pageZones
            stepNumbers += numbers.map(\.step)
            if !numbers.isEmpty { buildPages = (buildPages?.lowerBound ?? page.number)...page.number }
            lifeSize[page.number] = page.tokens.filter { $0.text == "1:1" }.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
            partialNumbers[page.number] = page.tokens.filter { ($0.integer ?? 0) > 0 && $0.fontSize > numberSize * 0.5 && $0.fontSize < numberSize * 0.95 }
        }
    }

    /// Position of a drawing within its step: the small number printed at its top left corner, or 99 for the final result.
    func partialStep(of rect: CGRect, page: Int) -> Int {
        let near = (partialNumbers[page] ?? []).filter { $0.rect.midX < rect.midX && $0.rect.midX > rect.minX - 60 && $0.rect.midY > rect.minY && $0.rect.midY < rect.maxY + 30 }
        let corner = CGPoint(x: rect.minX, y: rect.maxY)
        return near.min { hypot($0.rect.midX - corner.x, $0.rect.midY - corner.y) < hypot($1.rect.midX - corner.x, $1.rect.midY - corner.y) }?.integer ?? 99
    }

    func step(at point: CGPoint, page: Int) -> Int {
        zones[page]?.first { $0.rect.contains(point) }?.step ?? 0
    }

    /// The main numbers are the font size whose digits count 1, 2, 3… furthest through the manual.
    private static func stepNumberSize(_ pages: [Page]) -> CGFloat {
        var bySize: [Int: [Int]] = [:]
        for page in pages {
            for t in page.tokens { if let v = t.integer, v > 0, v < 5000 { bySize[Int((t.fontSize * 2).rounded()), default: []].append(v) } }
        }
        let chains = bySize.mapValues { values -> Int in
            var next = 1
            // Reading order inside a page is not guaranteed, so look the number up instead of scanning in order.
            let present = Set(values)
            while present.contains(next) { next += 1 }
            return next - 1
        }
        // Page numbers count up too, but step numbers are printed much larger.
        let best = chains.max { ($0.value >= 10 ? 1 : 0, $0.key) < ($1.value >= 10 ? 1 : 0, $1.key) }
        return CGFloat(best?.key ?? 52) / 2
    }
}
