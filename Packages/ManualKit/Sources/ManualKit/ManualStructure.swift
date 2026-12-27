import CoreGraphics
import Foundation

/// Everything the manual says in print: the parts list at the back, the steps, and which parts each step needs.
struct ManualStructure: Sendable {
    /// One parts-box entry with its place in the parts list.
    struct StepPart: Sendable { let part: LabeledPart, step: Int, match: PartMatcher.Match? }

    var inventory: [LabeledPart] = []
    var steps: StepReader
    var pages: [Int: ScannedPage] = [:]
    var parts: [StepPart] = []

    /// `progress` runs from 0 to 1, now and then with a part that was just found, and may be called from any thread.
    static func read(_ source: ManualSource, progress: @Sendable (Double, PartPicture?) -> Void = { _, _ in }) -> ManualStructure {
        let count = source.pageCount
        let results: [(page: ScannedPage, tokens: [TextToken], parts: [LabeledPart])?] = withoutActuallyEscaping(progress) { progress in
            let done = Counter()
            return Parallel.map(count) { i in
                guard let page = source.scan(page: i + 1) else { return nil }
                let tokens = source.tokens(onPage: i + 1), parts = PartsReader.read(page: page, tokens: tokens, source: source)
                progress(0.8 * Double(done.next()) / Double(count), parts.max { $0.picture.bounds.area < $1.picture.bounds.area }?.picture)
                return (page, tokens, parts)
            }
        }
        var inventory: [LabeledPart] = [], stepPages: [StepReader.Page] = [], pages: [Int: ScannedPage] = [:]
        for case let (page, tokens, parts)? in results {
            pages[page.number] = page
            let numbered = parts.filter { $0.elementID != nil }
            let isInventory = numbered.count >= 8
            if isInventory { inventory += numbered }
            stepPages.append(.init(number: page.number, bounds: page.bounds, tokens: tokens, separators: StepReader.separators(on: page), parts: isInventory ? [] : parts))
        }
        let steps = StepReader(pages: stepPages)
        let all = stepPages.flatMap { p in p.parts.enumerated().map { (part: $1, step: steps.stepOfPart[p.number]![$0]) } }

        var matcher = PartMatcher(entries: inventory.map(\.picture))
        func matches() -> [PartMatcher.Match?] { let m = matcher; return Parallel.map(all.count) { m.match(all[$0].part.picture) } }
        var found = matches()
        progress(0.9, nil)
        // Clear matches reveal how much larger parts boxes are drawn than the parts list; with that, the rest gets easier.
        let ratios = found.enumerated().compactMap { i, m -> Double? in
            guard let m, m.cost < 0.2, m.runnerUp - m.cost > 0.05 else { return nil }
            return (Double(all[i].part.picture.bounds.area) / Double(inventory[m.entry].picture.bounds.area)).squareRoot()
        }.sorted()
        if ratios.count > 20 { matcher.scale = ratios[ratios.count / 2]; found = matches() }
        progress(1, nil)
        return ManualStructure(inventory: inventory, steps: steps, pages: pages, parts: zip(all, found).map { StepPart(part: $0.part, step: $0.step, match: $1) })
    }
}

extension ManualStructure {
    /// All building drawings in the order they are built, optionally of some pages only.
    func drawings(_ source: ManualSource, pages wanted: [Int]? = nil) -> [Drawing] {
        let furniture = DrawingReader.furniture(Array(pages.values)), numbers = wanted ?? pages.keys.sorted()
        let partsOnPage = Dictionary(grouping: parts.map(\.part), by: \.page)
        let found: [[Drawing]] = Parallel.map(numbers.count) { i in
            guard let page = pages[numbers[i]] else { return [] }
            return DrawingReader.read(page: page, parts: partsOnPage[page.number] ?? [], steps: steps, furniture: furniture, source: source)
        }
        return found.flatMap { $0 }.sorted { ($0.step, $0.part, $0.page, -$0.rect.midY) < ($1.step, $1.part, $1.page, -$1.rect.midY) }
    }

    /// Catalogue entries each step calls for, with how many of each.
    var needs: [Int: [(entry: Int, quantity: Int)]] {
        var out: [Int: [(entry: Int, quantity: Int)]] = [:]
        for p in parts { if let m = p.match {
            if let i = out[p.step]?.firstIndex(where: { $0.entry == m.entry }) { out[p.step]![i].quantity += p.part.quantity } else { out[p.step, default: []].append((m.entry, p.part.quantity)) }
        } }
        return out
    }
}

/// Counts up from several threads.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

enum Parallel {
    /// Computes `n` values on all cores and returns them in order.
    static func map<T: Sendable>(_ n: Int, _ work: @escaping @Sendable (Int) -> T) -> [T] {
        nonisolated(unsafe) var out = [T?](repeating: nil, count: n)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: n) { i in autoreleasepool { let r = work(i); lock.withLock { out[i] = r } } }
        return out.map { $0! }
    }
}
