extension ManualIndex {
    /// A part that the steps of a page call for.
    public struct Need: Sendable, Hashable {
        /// Id of the element.
        public let element: Int
        /// How many of it all steps of the page take together.
        public var count: Int
    }

    /// What the steps of a page take, first things first. The parts list at the back belongs to no step.
    public func needs(ofPage number: Int) -> [Need] {
        let spots = (pages[number]?.spots ?? []).filter { $0.step != nil }
        var out: [Need] = []
        for s in spots.enumerated().sorted(by: { ($0.element.step!, $0.offset) < ($1.element.step!, $1.offset) }).map(\.element) {
            if let i = out.firstIndex(where: { $0.element == s.element }) { out[i].count += s.quantity } else { out.append(Need(element: s.element, count: s.quantity)) }
        }
        return out
    }

    /// Everything in the bags that are open while somebody builds the steps of a page. Nothing if it has no steps, or if the manual does not say
    /// which bag they belong to.
    public func openBags(atPage number: Int) -> Set<Int>? {
        guard bags.count > 1, let page = pages[number] else { return nil }
        func bag(_ step: Int) -> Int? { bags.lastIndex { $0 <= step } }
        let open = Set((page.spots.compactMap(\.step) + page.drawings.map(\.step)).compactMap(bag))
        return open.isEmpty ? nil : Set(pages.values.flatMap(\.spots).filter { $0.step.flatMap(bag).map(open.contains) == true }.map(\.element))
    }
}
