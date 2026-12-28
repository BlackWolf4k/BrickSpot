import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

@Suite struct PageNeedsTests {
    private static func index(_ pages: [Int: [(element: Int, quantity: Int, step: Int?)]]) -> ManualIndex {
        ManualIndex(version: 0, source: "", elements: [], pages: pages.mapValues { spots in .init(spots: spots.map { .init(rect: .zero, element: $0.element, quantity: $0.quantity, step: $0.step) }, drawings: []) }, stepCount: 0)
    }

    @Test func stepsOfAPageAreAddedUp() {
        let index = Self.index([88: [(4, 1, 109), (7, 2, 109), (7, 1, 108), (2, 3, 108)]])
        #expect(index.needs(ofPage: 88) == [.init(element: 7, count: 3), .init(element: 2, count: 3), .init(element: 4, count: 1)])
    }

    @Test func partsListAndPagesWithoutStepsNeedNothing() {
        let index = Self.index([3: [], 205: [(1, 12, nil), (2, 4, nil)]])
        #expect(index.needs(ofPage: 3).isEmpty && index.needs(ofPage: 205).isEmpty && index.needs(ofPage: 9).isEmpty)
    }
}
