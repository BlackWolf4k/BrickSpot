import Foundation

/// How the pages of a printed book lie next to each other: the cover alone, then even pages on the left and odd ones on the right.
public struct BookLayout: Sendable, Equatable {
    public struct Spread: Sendable, Equatable {
        public let left: Int?
        public let right: Int?
        public var pages: [Int] { [left, right].compactMap { $0 } }
        /// The front or back cover, shown by itself.
        public var isSingle: Bool { left == nil || right == nil }
    }

    public let pageCount: Int

    public init(pageCount: Int) { self.pageCount = max(0, pageCount) }

    public var spreadCount: Int { pageCount == 0 ? 0 : pageCount / 2 + 1 }

    /// Page numbers start at 1, spreads at 0.
    public func spread(_ n: Int) -> Spread {
        func page(_ p: Int) -> Int? { p >= 1 && p <= pageCount ? p : nil }
        return Spread(left: page(2 * n), right: page(2 * n + 1))
    }

    public func spreadNumber(ofPage page: Int) -> Int { min(max(0, page / 2), max(0, spreadCount - 1)) }
}
