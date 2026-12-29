#if !RELEASE
import CoreGraphics
import ManualKit
import SwiftUI

/// One running import and what its popup shows.
@Observable
final class ImportJob {
    let url: URL
    private(set) var stage = ImportProgress.Stage.readingPages
    private(set) var fraction = 0.0
    private(set) var step: Int?
    private(set) var stepCount: Int?
    private(set) var picture: CGImage?
    private var task: Task<ManualIndex, any Error>?

    init(url: URL) { self.url = url }

    /// How far it has come, in words.
    var detail: String {
        switch stage {
        case .readingPages: "Collecting the parts"
        case .findingPieces: if let step, let stepCount { "Step \(step) of \(stepCount)" } else { "Following the steps" }
        case .saving: "Almost done"
        }
    }

    func run() async throws -> ManualIndex {
        // Keep going at full speed when the user looks at something else in the meantime.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Reading a manual")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let inbox = Inbox(), url = url
        let work = Task.detached(priority: .userInitiated) { try ManualImporter.run(url, library: ProjectFolder.library()) { inbox.post($0) } }
        task = work
        // Results arrive in bursts; playing them back at a steady pace makes the model grow like a flip-book.
        let playback = Task {
            while !Task.isCancelled {
                if let next = inbox.next() { show(next) }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        defer { playback.cancel() }
        let index = try await work.value
        // Let the flip-book reach its last page instead of vanishing halfway.
        for _ in 0..<25 where !inbox.isEmpty { try await Task.sleep(for: .milliseconds(40)) }
        try await Task.sleep(for: .milliseconds(450))
        return index
    }

    func cancel() { task?.cancel() }

    private func show(_ p: ImportProgress) {
        stage = p.stage
        fraction = max(fraction, p.fraction)
        if let s = p.step { step = s; stepCount = p.stepCount }
        if let new = p.picture { picture = new }
    }

    /// Collects progress from the background threads.
    private nonisolated final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [ImportProgress] = []

        func post(_ p: ImportProgress) { lock.withLock { waiting.append(p) } }

        var isEmpty: Bool { lock.withLock { waiting.isEmpty } }

        /// The next moment worth showing; skips ahead when a burst came in.
        func next() -> ImportProgress? {
            lock.withLock {
                guard !waiting.isEmpty else { return nil }
                let skip = max(1, waiting.count / 8), batch = waiting.prefix(skip)
                waiting.removeFirst(skip)
                var last = batch.last!
                if last.picture == nil { last.picture = batch.last { $0.picture != nil }?.picture }
                return last
            }
        }
    }
}
#endif
