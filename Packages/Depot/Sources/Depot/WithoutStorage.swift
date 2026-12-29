#if WITHOUT_STORAGE || !os(macOS)
import Foundation

/// All that is left of this package in versions of the app that are passed on, and on the iPad, which has no `ssh`. Nobody can make a depot there, so
/// nothing that the app collects ever leaves it, and the code that could send it is not even in there.
public actor Depot {
    public enum Shelf: Sendable { case gold, reports, recordings }
    private init() {}
    public func keep(_ data: Data, as name: String, on shelf: Shelf, isMore: Bool = false) {}
    public func finish(within time: Duration) -> Bool { true }
    public nonisolated static func hangUp() {}
}
#endif
