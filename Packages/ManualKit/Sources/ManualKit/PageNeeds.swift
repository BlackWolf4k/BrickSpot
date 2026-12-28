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
}
