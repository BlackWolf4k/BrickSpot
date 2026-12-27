import ManualKit
import SwiftUI

/// What the whole window is about: the open manual, a running import, and the piece being looked for.
@Observable
final class AppModel {
    private(set) var reader: Reader?
    private(set) var job: ImportJob?
    private(set) var problem: String?
    /// The piece to find with the camera; the camera side is in front while this is set.
    private(set) var target: PieceTarget?
    /// Where the camera side opens from, as a share of the window.
    private(set) var origin = UnitPoint.center
    let spotter = Spotter()
    /// Until it is known which manual to show.
    private(set) var isStarting = true
    var isChoosingFile = false

    private static let lastManual = "LastManual"

    /// Picks up where the user left off, or the manual that lies in the `Manuals` folder.
    func openLastManual() async {
        let known = [Settings.argument("manual"), Settings.value(Self.lastManual)].compactMap { $0.map { URL(fileURLWithPath: $0) } }
        let url = await Self.manual(known: known)
        isStarting = false
        if reader == nil, let url { open(url) }
    }

    func open(_ url: URL) {
        guard url.pathExtension.lowercased() == "pdf", let pages = PageStore(url: url) else {
            problem = "“\(url.lastPathComponent)” could not be opened. Choose a building manual in PDF format."
            return
        }
        job?.cancel()
        job = nil
        target = nil
        problem = nil
        let reader = Reader(url: url, pages: pages)
        self.reader = reader
        Settings.set(url.path, for: Self.lastManual)
        // Pages can be read right away; the pieces follow as soon as the index is loaded or made.
        Task {
            if let index = await Self.savedIndex(for: url) { use(index, in: reader) } else if self.reader === reader { startImport(of: reader) }
        }
    }

    func importAgain() {
        if let reader, job == nil { startImport(of: reader) }
    }

    func cancelImport() {
        job?.cancel()
        job = nil
    }

    func dismissProblem() { problem = nil }

    /// Turns to the camera side to look for a piece; `origin` is where it was clicked.
    func look(for target: PieceTarget, from origin: UnitPoint) {
        self.origin = origin
        withAnimation(.sideSwitch) { self.target = target }
        spotter.look(for: target.element, step: target.step, count: target.quantityInStep ?? 1)
    }

    func backToManual() {
        withAnimation(.sideSwitch) { target = nil }
        spotter.rest()
    }

    /// The piece was taken for the wrong part: goes back and lets the user say what it is.
    func correctTarget() {
        guard let hit = target?.hit else { return }
        backToManual()
        reader?.ask(about: hit)
    }

    // MARK: Details

    private func use(_ index: ManualIndex, in reader: Reader) {
        reader.use(index)
        if self.reader === reader { spotter.prepare(index.elements) }
    }

    private func startImport(of reader: Reader) {
        let job = ImportJob(url: reader.url)
        withAnimation(.snappy) { self.job = job }
        Task {
            do {
                let index = try await job.run()
                use(index, in: reader)
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
            if self.job === job { withAnimation(.snappy) { self.job = nil } }
        }
    }

    @concurrent private static func savedIndex(for url: URL) async -> ManualIndex? { ManualIndex.load(for: url) }

    /// The first of the known manuals that is still there, or else the first one in the `Manuals` folder next to the app or in the project it was
    /// built from. Runs away from the main thread, because macOS holds the first look into a folder until the user has allowed it.
    @concurrent private static func manual(known: [URL]) async -> URL? {
        if let last = known.first(where: { (try? FileHandle(forReadingFrom: $0).read(upToCount: 1)) != nil }) { return last }
        for folder in ProjectFolder.places("Manuals") {
            var files: [URL] = []
            if let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) { while let file = all.nextObject() as? URL { files.append(file) } }
            if let first = files.filter({ $0.pathExtension.lowercased() == "pdf" }).min(by: { $0.path < $1.path }) { return first }
        }
        return nil
    }
}

/// The piece the camera has to find.
struct PieceTarget: Equatable {
    let element: ManualIndex.Element
    /// Where it was picked in the manual.
    let hit: PiecePointer.Hit
    /// The step it was picked in; nil when it came from the parts list.
    let step: Int?
    /// How many that step needs.
    let quantityInStep: Int?
    /// Outline of `element.picture` in the unit square, y down.
    let outline: CGPath
}

extension Animation {
    /// Quick on purpose: the other side should be there before the hand has left the mouse.
    static let sideSwitch = Animation.timingCurve(0.3, 0, 0.1, 1, duration: 0.32)
}
