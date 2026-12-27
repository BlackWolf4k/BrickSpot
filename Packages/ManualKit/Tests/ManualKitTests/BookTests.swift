import CoreGraphics
import Foundation
import Testing
@testable import ManualKit

@Suite struct BookTests {
    @Test func coverStandsAloneAndEvenPagesAreLeft() {
        let book = BookLayout(pageCount: 208)
        #expect(book.spreadCount == 105)
        #expect(book.spread(0) == .init(left: nil, right: 1))
        #expect(book.spread(31) == .init(left: 62, right: 63))
        #expect(book.spread(104) == .init(left: 208, right: nil))
        #expect(book.spread(0).isSingle && !book.spread(31).isSingle && book.spread(104).isSingle)
    }

    @Test(arguments: [1, 2, 3, 7, 208]) func everyPageIsOnItsSpread(count: Int) {
        let book = BookLayout(pageCount: count)
        for page in 1...count { #expect(book.spread(book.spreadNumber(ofPage: page)).pages.contains(page)) }
        #expect((0..<book.spreadCount).flatMap { book.spread($0).pages } == Array(1...count))
    }

    @Test func pagesOutsideTheBookLeadToItsEnds() {
        let book = BookLayout(pageCount: 10)
        #expect(book.spreadNumber(ofPage: -3) == 0)
        #expect(book.spreadNumber(ofPage: 99) == book.spreadCount - 1)
        #expect(BookLayout(pageCount: 0).spreadCount == 0)
    }
}
