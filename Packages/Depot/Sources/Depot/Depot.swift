#if os(macOS) && !WITHOUT_STORAGE
import Foundation

/// Where BrickSpot keeps what it collects: a folder on another computer, used as a ring. Once a shelf is full, its oldest files make room for new
/// ones. Only what the user has checked stays for good.
///
/// Everything waits in memory until it is there. A computer that sleeps, or a network that is gone, only delays it.
public actor Depot {
    /// Where the folder is. This is not part of the project, because it says something about the user's home.
    public struct Place: Codable, Sendable, Equatable {
        /// As `ssh` knows it, which may be a name from the user's own settings.
        public var host: String
        public var path: String
        /// How much all shelves together may hold.
        public var gigabytes: Double

        public init(host: String, path: String, gigabytes: Double) { self.host = host; self.path = path; self.gigabytes = gigabytes }

        /// From a file like `{"host": "nas", "path": "/home/bricks", "gigabytes": 25}`.
        public init?(contentsOf file: URL) {
            guard let data = try? Data(contentsOf: file), let place = try? JSONDecoder().decode(Place.self, from: data) else { return nil }
            self = place
        }
    }

    /// Shelves fill up on their own, so that clips, which are large, never push out what the user said, which is small.
    public enum Shelf: String, CaseIterable, Sendable {
        /// Tables that the user has gone through and saved. Nobody can make them again, so they are never thrown away.
        case gold
        /// What the user said about the lights, with the pictures of that moment.
        case reports
        /// Pictures and clips of the table, to test the search with.
        case recordings

        /// How much it may fill of what the gold leaves; nothing if it keeps everything.
        var share: Double? { switch self { case .gold: nil; case .reports: 0.2; case .recordings: 0.8 } }
    }

    /// How it is going, for whoever wants to show it.
    public struct State: Sendable, Equatable {
        /// Files that are not there yet, and what is in the way.
        public var waiting = 0, problem: String?
        /// Bytes on all shelves, once somebody has looked.
        public var used: Int64?
    }

    public nonisolated let place: Place
    public private(set) var state = State() { didSet { if state != oldValue { onChange?(state) } } }
    private var onChange: (@Sendable (State) -> Void)?

    private struct Parcel {
        let shelf: Shelf, name: String, data: Data, isMore: Bool
        /// Where it begins in its file, if that is more than its own. This is settled once: after a broken connection the same is written again,
        /// and not twice.
        var start: Int64?
    }
    private let folder: RemoteFolder
    private var queue: [Parcel] = [], work: Task<Void, Never>?, goodbye: Task<Void, Never>?
    /// The files on each shelf, oldest first; nil before the first look.
    private var stock: [Shelf: [RemoteFolder.File]] = [:]

    /// Pauses after each time it did not work. A computer that sleeps takes half a minute to wake up.
    private static let pauses: [Duration] = [.seconds(3), .seconds(8), .seconds(15), .seconds(30), .seconds(60)]
    /// So much may wait in memory. Beyond that, the oldest recordings are given up, and then the oldest pictures.
    private static let patience = 300_000_000
    /// After so long without anything to do, the other computer may sleep.
    private static let idle = Duration.seconds(45)

    public init(_ place: Place) { self.init(place, folder: RemoteFolder(host: place.host, path: place.path)) }

    init(_ place: Place, folder: RemoteFolder) { self.place = place; self.folder = folder }

    public func watch(_ onChange: @escaping @Sendable (State) -> Void) { self.onChange = onChange; onChange(state) }

    // MARK: Putting something there

    /// Puts something on a shelf, as soon as that is possible. `isMore` adds to the end of a file instead.
    public func keep(_ data: Data, as name: String, on shelf: Shelf, isMore: Bool = false) {
        queue.append(Parcel(shelf: shelf, name: name, data: data, isMore: isMore))
        while queue.reduce(0, { $0 + $1.data.count }) > Self.patience, let i = queue.dropFirst().firstIndex(where: { $0.shelf == .recordings }) ?? queue.dropFirst().firstIndex(where: { !$0.isMore && $0.shelf != .gold }) { queue.remove(at: i) }
        state.waiting = queue.count
        start()
    }

    /// Wakes the other computer up, and looks at what is there.
    public func prepare() { start() }

    /// Waits until everything is there, but not longer than that. Says whether it is.
    public func finish(within time: Duration) async -> Bool {
        guard !queue.isEmpty else { return true }
        let end = ContinuousClock.now + time
        start()
        while !queue.isEmpty, .now < end { try? await Task.sleep(for: .milliseconds(100)) }
        return queue.isEmpty
    }

    private func start() {
        goodbye?.cancel()
        if work == nil { work = Task { await deliver() } }
    }

    private func deliver() async {
        var tries = 0
        while !Task.isCancelled {
            do {
                if stock.isEmpty { try await look() }
                while var p = queue.first {
                    try await makeRoom(for: Int64(p.data.count), on: p.shelf)
                    let name = "\(p.shelf.rawValue)/\(p.name)"
                    if p.isMore, p.start == nil {
                        p.start = try await folder.size(of: name)
                        // The first one never leaves the queue unless it is there.
                        queue[0].start = p.start
                    }
                    if let start = p.start { try await folder.write(p.data, to: name, at: start) } else { try await folder.write(p.data, to: name) }
                    note(p)
                    queue.removeFirst()
                    tries = 0
                    state = State(waiting: queue.count, used: used)
                }
                state = State(waiting: 0, used: used)
                break
            } catch {
                state.problem = error.localizedDescription
                await folder.disconnect()
                // Without anything to deliver there is no hurry.
                if queue.isEmpty, tries >= Self.pauses.count { break }
                try? await Task.sleep(for: Self.pauses[min(tries, Self.pauses.count - 1)])
                tries += 1
            }
        }
        work = nil
        goodbye?.cancel()
        goodbye = Task {
            try? await Task.sleep(for: Self.idle)
            if !Task.isCancelled { await folder.disconnect() }
        }
    }

    // MARK: The ring

    private var used: Int64 { Shelf.allCases.reduce(0) { $0 + size(of: $1) } }

    private func size(of shelf: Shelf) -> Int64 { stock[shelf]?.reduce(0) { $0 + $1.size } ?? 0 }

    private func limit(of shelf: Shelf) -> Int64? { shelf.share.map { Int64(max(0, place.gigabytes * 1e9 - Double(size(of: .gold))) * $0) } }

    private func look() async throws {
        for shelf in Shelf.allCases {
            try await folder.makeFolder(shelf.rawValue)
            stock[shelf] = try await folder.files(in: shelf.rawValue).filter { !$0.isFolder }.sorted { $0.modified < $1.modified }
        }
        state.used = used
        state.problem = nil
    }

    /// Lists of what was said stay, because they are tiny.
    private func makeRoom(for size: Int64, on shelf: Shelf) async throws {
        guard let limit = limit(of: shelf) else { return }
        var files = stock[shelf] ?? [], sum = files.reduce(0) { $0 + $1.size }
        while sum + size > limit, let i = files.firstIndex(where: { !$0.name.hasSuffix(".jsonl") }) {
            let old = files.remove(at: i)
            // Somebody else may have been faster.
            do { try await folder.remove("\(shelf.rawValue)/\(old.name)") } catch RemoteFolder.Problem.refused { }
            sum -= old.size
            stock[shelf] = files
        }
    }

    private func note(_ p: Parcel) {
        var files = stock[p.shelf] ?? []
        let old = files.firstIndex { $0.name == p.name }.map { files.remove(at: $0).size } ?? 0
        files.append(RemoteFolder.File(name: p.name, size: Int64(p.data.count) + (p.isMore ? old : 0), modified: .now, isFolder: false))
        stock[p.shelf] = files
    }

    // MARK: Getting it back

    public func read(_ name: String, on shelf: Shelf) async throws -> Data { try await folder.read("\(shelf.rawValue)/\(name)") }

    /// Everything on a shelf, oldest first.
    public func files(on shelf: Shelf) async throws -> [RemoteFolder.File] {
        try await look()
        return stock[shelf] ?? []
    }

    /// Takes a file off a shelf.
    public func remove(_ name: String, on shelf: Shelf) async throws {
        try await folder.remove("\(shelf.rawValue)/\(name)")
        stock[shelf]?.removeAll { $0.name == name }
    }

    public func disconnect() async { await folder.disconnect() }

    /// Ends every connection at once, for when the app itself ends. Whatever is still on its way does not arrive.
    public nonisolated static func hangUp() { Connection.endAll() }
}
#endif
