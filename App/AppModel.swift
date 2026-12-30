import ManualKit
import SwiftUI

/// What the whole window is about: the open manual, a running import, and the piece that is to be lit up on the table.
@Observable
final class AppModel {
    private(set) var reader: Reader?
    #if RELEASE
    @ObservationIgnored private var reading: Task<Void, Never>?
    #else
    private(set) var job: ImportJob?
    #endif
    private(set) var problem: String?
    /// The piece that was picked in the manual, which stays lit up on the table.
    private(set) var target: PieceTarget?
    /// The piece that the pointer rests on, which is lit up for that long; all that it may be if the manual does not tell for sure.
    private(set) var pointed: [PieceTarget] = []
    let spotter = Spotter()
    #if os(macOS) && !RELEASE
    /// For an iPad's browser.
    let share = WebShare()
    #endif
    /// Until it is known which manual to show.
    private(set) var isStarting = true
    #if RELEASE
    /// Name of the last manual, if it could not be opened again.
    private(set) var lost: String?
    #endif
    var isChoosingFile = false
    #if os(iOS)
    /// A Mac has a window of its own for them.
    var showsSettings = false
    #endif

    private static let lastManual = "LastManual"

    #if RELEASE
    /// Goes back to where the user left off. If the manual is not there any more, or there was none, the window asks for one. And macOS asks whether
    /// the app may use the camera.
    func start() async {
        async let camera: Void = spotter.camera.prepare()
        await openLast()
        await camera
    }

    private func openLast() async {
        defer { isStarting = false }
        guard let last = Settings.bookmark else { return }
        let file = URL(fileURLWithPath: last.path)
        // macOS may ask about the folder first, or the file lies on a slow computer. Nobody should look at an empty window for so long.
        let patience = Task {
            try await Task.sleep(for: .seconds(1))
            isStarting = false
        }
        let isThere = await Self.canBeRead(file)
        patience.cancel()
        guard reader == nil else { return }
        if isThere { open(file) } else { lost = file.lastPathComponent }
    }

    /// Keeps the open page for the next start, as soon as it is known that this is a building manual. In the last one, pages may be turned before.
    private func setBookmark() {
        guard let reader, reader.pointer != nil || Settings.bookmark?.path == reader.url.path else { return }
        Settings.bookmark = Settings.Bookmark(path: reader.url.path, page: reader.page)
        lost = nil
    }

    /// Leaves out a file at the next start that turned out to be of no use.
    private func dropBookmark(of file: URL) { if Settings.bookmark?.path == file.path { Settings.bookmark = nil } }
    #else
    /// Picks up where the user left off, or the manual that lies in the `Manuals` folder.
    func start() async {
        let known = [Settings.argument("manual"), Settings.value(Self.lastManual)].compactMap { $0.map(ProjectFolder.file) }
        let url = await Self.manual(known: known)
        isStarting = false
        if reader == nil, let url { open(url) }
        #if os(macOS)
        share.open(for: self)
        #endif
    }
    #endif

    /// Opens a manual that the user has chosen somewhere.
    func bring(_ file: URL) {
        #if os(macOS)
        open(file)
        #else
        guard file.pathExtension.lowercased() == "pdf" else { return open(file) }
        Task { do { open(try await ProjectFolder.keep(file)) } catch { problem = error.localizedDescription } }
        #endif
    }

    func open(_ url: URL) {
        guard url.pathExtension.lowercased() == "pdf", let pages = PageStore(url: url) else {
            problem = "“\(url.lastPathComponent)” could not be opened. Choose a building manual in PDF format."
            #if RELEASE
            dropBookmark(of: url)
            #endif
            return
        }
        #if RELEASE
        reading?.cancel()
        #else
        job?.cancel()
        job = nil
        #endif
        look(for: nil)
        problem = nil
        let reader = Reader(url: url, pages: pages)
        #if RELEASE
        // By name, because the file may have been moved in the meantime.
        if let last = Settings.bookmark, URL(fileURLWithPath: last.path).lastPathComponent == url.lastPathComponent { reader.show(page: last.page) }
        #endif
        reader.onPage = { [weak self, weak reader] in if let self, self.reader === reader { pageChanged() } }
        self.reader = reader
        pageChanged()
        Settings.set(url.path, for: Self.lastManual)
        #if RELEASE
        reading = Task { await read(for: reader) }
        #else
        // Pages can be read right away; the pieces follow as soon as the index is loaded or made.
        Task {
            if let index = await Self.savedIndex(for: url) { use(index, in: reader) } else if self.reader === reader { startImport(of: reader) }
        }
        #endif
    }

    #if !RELEASE
    func importAgain() {
        if let reader, job == nil { startImport(of: reader) }
    }

    func cancelImport() {
        job?.cancel()
        job = nil
    }
    #endif

    func dismissProblem() { problem = nil }

    /// Lights up a piece on the table and keeps it lit, or puts it away.
    func look(for target: PieceTarget?) {
        self.target = target
        pointed = []
        if let target { spotter.look(for: target.element, step: target.step, count: target.quantityInStep ?? 1) } else { spotter.putAway() }
    }

    /// The pointer has come to rest on a piece, or has left it.
    func point(at hit: PiecePointer.Hit?) {
        var new = hit.flatMap { reader?.targets(for: $0) } ?? []
        // The picked one is lit already.
        if new.count == 1, new[0].element.id == target?.element.id, new[0].step == target?.step { new = [] }
        guard new != pointed else { return }
        pointed = new
        spotter.point(at: new.map(\.element), step: new.first?.step, count: new.count == 1 ? new[0].quantityInStep ?? 1 : 1)
    }

    /// The piece was taken for the wrong part: lets the user say what it is.
    func correctTarget() {
        guard let hit = target?.hit else { return }
        look(for: nil)
        reader?.ask(about: hit)
    }

    /// The table is searched for whatever the open page needs, before anybody asks.
    private func pageChanged() {
        point(at: nil)
        if let target, target.hit.page != reader?.page { look(for: nil) }
        spotter.expect(reader?.needs ?? [], openBags: reader?.openBags)
        #if RELEASE
        setBookmark()
        #endif
    }

    // MARK: Details

    private func use(_ index: ManualIndex, in reader: Reader) {
        if self.reader === reader { spotter.prepare(index.elements) }
        reader.use(index)
    }

    #if RELEASE
    /// Reads a manual that is already in use: what the steps need is known after a few seconds, and the drawings follow page by page. As the
    /// result is not saved, this happens whenever a manual is opened.
    private func read(for reader: Reader) async {
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Reading a manual")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let (stages, sink) = AsyncThrowingStream.makeStream(of: ManualImporter.Reading.self, bufferingPolicy: .bufferingNewest(1)), url = reader.url
        // The search on the table comes first.
        let work = Task.detached(priority: .utility) {
            do {
                try ManualImporter.read(url, library: ProjectFolder.library(), early: { sink.yield($0) })
                sink.finish()
            } catch { sink.finish(throwing: error) }
        }
        sink.onTermination = { _ in work.cancel() }
        do {
            for try await stage in stages {
                guard self.reader === reader else { return }
                let isFirst = reader.pointer == nil
                if isFirst { use(stage.index, in: reader) }
                reader.add(stage)
                // Nothing is built on the cover: go where there are bricks to look for, unless somebody is leafing through already.
                if isFirst, reader.page == 1 { reader.goToFirstStep() }
            }
        } catch is CancellationError {
        } catch {
            guard self.reader === reader else { return }
            // Without a manual, there is nothing to do but to choose another one.
            problem = error.localizedDescription
            dropBookmark(of: reader.url)
            self.reader = nil
            spotter.rest()
        }
    }
    #else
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
        if let last = known.first(where: isReadable) { return last }
        for folder in ProjectFolder.places("Manuals") {
            var files: [URL] = []
            if let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) { while let file = all.nextObject() as? URL { files.append(file) } }
            if let first = files.filter({ $0.pathExtension.lowercased() == "pdf" }).min(by: { $0.path < $1.path }) { return first }
        }
        return nil
    }
    #endif

    #if RELEASE
    @concurrent private static func canBeRead(_ file: URL) async -> Bool { isReadable(file) }
    #endif

    /// Not on the main thread, because macOS holds the first look into a folder until the user has allowed it.
    nonisolated private static func isReadable(_ file: URL) -> Bool { (try? FileHandle(forReadingFrom: file).read(upToCount: 1)) != nil }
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
