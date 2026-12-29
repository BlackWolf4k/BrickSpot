import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

@Suite struct PageNeedsTests {
    private static func index(_ pages: [Int: [(element: Int, quantity: Int, step: Int?)]], bags: [Int] = []) -> ManualIndex {
        ManualIndex(version: 0, source: "", elements: [], pages: pages.mapValues { spots in .init(spots: spots.map { .init(rect: .zero, element: $0.element, quantity: $0.quantity, step: $0.step) }, drawings: []) }, stepCount: 0, bags: bags)
    }

    @Test func stepsOfAPageAreAddedUp() {
        let index = Self.index([88: [(4, 1, 109), (7, 2, 109), (7, 1, 108), (2, 3, 108)]])
        #expect(index.needs(ofPage: 88) == [.init(element: 7, count: 3), .init(element: 2, count: 3), .init(element: 4, count: 1)])
    }

    @Test func partsListAndPagesWithoutStepsNeedNothing() {
        let index = Self.index([3: [], 205: [(1, 12, nil), (2, 4, nil)]])
        #expect(index.needs(ofPage: 3).isEmpty && index.needs(ofPage: 205).isEmpty && index.needs(ofPage: 9).isEmpty)
    }

    /// The second bag is opened at step 5, in the middle of page 12.
    @Test func openBagsHoldWhatTheirStepsNeed() {
        let pages: [Int: [(element: Int, quantity: Int, step: Int?)]] = [10: [(1, 1, 1), (2, 1, 2)], 11: [(3, 4, 3)], 12: [(2, 1, 4), (4, 1, 5)], 13: [(5, 2, 6)], 14: [(6, 1, 9)], 205: [(1, 1, nil), (6, 1, nil)]]
        let index = Self.index(pages, bags: [1, 5, 8])
        #expect(index.openBags(atPage: 10) == [1, 2, 3] && index.openBags(atPage: 13) == [4, 5] && index.openBags(atPage: 14) == [6])
        #expect(index.openBags(atPage: 12) == [1, 2, 3, 4, 5])
        // Neither the parts list nor a manual that does not number its bags says anything about it.
        #expect(index.openBags(atPage: 205) == nil && index.openBags(atPage: 99) == nil && Self.index(pages).openBags(atPage: 10) == nil)
    }
}
