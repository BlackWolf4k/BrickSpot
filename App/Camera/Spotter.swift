import ManualKit
import PieceFinder
import SwiftUI
import simd

/// Watches the table and knows where things lie before anybody asks. Whenever the table changes or a page is turned, it searches one still
/// picture for every part the open page needs, in the background, and once with the flash if room light does not show them all. Nothing lights
/// up for that. A piece that the pointer rests on, or that was picked, therefore usually lights up at once; if it is not known yet, it is
/// searched first.
@Observable
final class Spotter {
    /// How the search for the piece that is asked for is going, or what keeps the table from being searched at all.
    enum Phase: Equatable {
        case looking
        /// Once more, with the flash.
        case flashing
        /// Finding out how high the camera stands, at the beginning and whenever it may have been moved.
        case measuring
        case dark
        /// The iPhone has paused its camera, and only shows a still picture.
        case paused
        /// Nothing to go by: no bricks in the picture, or too few on their own to tell how high the camera is.
        case empty, lost
        /// The part library, which knows the shapes, is missing.
        case blind
        case done

        var isSearching: Bool { [.looking, .flashing, .measuring].contains(self) }
    }

    /// A place where the piece that is asked for lies or may lie, lit up in the live picture.
    struct Light: Identifiable, Equatable {
        enum State {
            case lit, covered
            #if !RELEASE
            case taken
            #endif
        }

        let id: Int
        let place: Place
        var state = State.lit

        /// Whether the piece still lies there. In the version that is passed on, the light just goes out when it does not.
        var isThere: Bool {
            #if RELEASE
            true
            #else
            state != .taken
            #endif
        }
        var isSure: Bool { place.isSure }
        var outline: [SIMD2<Float>] { place.outline }
        var middle: SIMD2<Float> { place.middle }

        /// Whether somebody who points there means this light. `proportion` is the width of the picture for a height of 1.
        func isAt(_ p: SIMD2<Float>, proportion: Float) -> Bool {
            let k = SIMD2(1, 1 / proportion), size = outline.map { simd_distance($0 * k, middle * k) }.max() ?? 0
            var isIn = false, b = outline.last ?? .zero
            for a in outline { if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isIn.toggle() }; b = a }
            return isIn || simd_distance(p * k, middle * k) < max(0.008, size * 0.5)
        }
    }

    /// How many of the parts that the open page needs have been found on the table.
    struct Progress: Equatable { var found = 0, total = 0, isDone = false }

    let camera = CameraLink()
    private(set) var progress = Progress()
    /// The piece that was picked in the manual, and the one that the pointer rests on, which comes first for that long.
    private(set) var picked: Quest?
    private(set) var pointed: Quest?
    /// What keeps the table from being searched: any phase but those of a quest.
    private var obstacle: Phase?

    var phase: Phase {
        guard obstacle == nil, let quest else { return obstacle ?? .done }
        // For a piece under the pointer, the search for the whole page may still show more.
        return !quest.isPicked && quest.phase == .done && !progress.isDone && quest.lights.count(where: \.isSure) < quest.count ? .looking : quest.phase
    }
    var lights: [Light] { quest?.lights ?? [] }
    /// Whether the part library knows what the piece looks like.
    var isKnown: Bool { quest?.isKnown ?? true }
    #if RELEASE
    /// Whether some of the pieces that were lit up have been taken.
    var isTouched: Bool { quest?.isTouched ?? false }
    #else
    var takenCount: Int { quest?.takenCount ?? 0 }
    #endif

    /// Whether a photo with flash may show what room light does not. It is only taken for a picked piece, or for the whole page.
    var canLookCloser: Bool { usesFlash && camera.feed?.hasFlash == true && seen.map { !$0.isFlashed && !$0.hasGoodPhoto } ?? false }

    private var quest: Quest? { pointed ?? picked }
    private var quests: [Quest] { [pointed, picked].compactMap { $0 } }

    /// Whether the flash may help out.
    var usesFlash = Settings.value("Flash") ?? true {
        didSet { Settings.set(usesFlash, for: "Flash"); restart() }
    }

    /// The size of the live picture and its frame rate. A change switches the camera off and on again.
    var capture: Capture {
        get { camera.capture }
        set {
            guard newValue != camera.capture else { return }
            camera.capture = newValue
            guard camera.feed is LiveCamera else { return }
            close()
            wake()
        }
    }

    /// All parts of the set, by their numbers in the manual.
    @ObservationIgnored private var elements: [Int: ManualIndex.Element] = [:]
    /// What the open page needs.
    @ObservationIgnored private var needs: [ManualIndex.Need] = []
    /// Everything in the bags that are open now, which most likely lies on the table; nothing if the manual does not number them.
    @ObservationIgnored private var openBags: Set<Int>?
    /// When the last page was turned, and whether that was so soon after the one before that nobody can have read it.
    @ObservationIgnored private var lastTurn: ContinuousClock.Instant?
    @ObservationIgnored private var isLeafing = false
    /// Whether the open page has had its photo with flash, or does not need one.
    @ObservationIgnored private var isPhotoSettled = false
    @ObservationIgnored private var finder: Task<Finder?, Never>?
    /// Parts that cannot be found, because the part library does not know what they look like.
    @ObservationIgnored private var shapeless: Set<Int> = []
    @ObservationIgnored private var memory = TableMemory()
    @ObservationIgnored private var seen: Seen?
    /// Everything that follows the table, one thing after the other, and the search for what nobody has asked for yet, next to it.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var ahead: Task<Void, Never>?
    /// Looks for the piece under the pointer, next to all that.
    @ObservationIgnored private var pointing: Task<Void, Never>?
    /// A photo with flash that is being taken. It goes on whatever else is asked for in the meantime.
    @ObservationIgnored private var photographing: Task<Void, Never>?
    @ObservationIgnored private var survey: Task<Void, Never>?
    /// How the light falls on the table, measured all the time, and how it was when it last mattered.
    @ObservationIgnored private var meter = LightMeter()
    @ObservationIgnored private var metering: Task<Void, Never>?
    @ObservationIgnored private var isMetering = true
    @ObservationIgnored private var lighting = TableLight()
    /// From photos to the live picture, which is the same for all photos of a camera.
    @ObservationIgnored private var mapping: PhotoMapping?
    @ObservationIgnored private var lastLight = 0
    /// When the table was looked at from which a lit piece has disappeared since.
    @ObservationIgnored private var touched: Date?
    #if !RELEASE
    /// The table before the last piece was taken.
    @ObservationIgnored private var beforeTaking: Seen?
    /// Pieces that were picked up a short time ago.
    @ObservationIgnored private var pickups: [Pickup] = []
    #endif
    /// When somebody last did something, here or on the table.
    @ObservationIgnored private var lastStir = ContinuousClock.now
    #if DEBUG
    @ObservationIgnored private(set) var flashCount = 0
    #if RELEASE
    var reported: String { isTouched ? "touched" : "untouched" }
    #else
    /// What became of pieces that were picked up so far, or what is thought of those that were a short time ago.
    @ObservationIgnored private var sent: [String] = []
    var reported: String { "taken \(takenCount) reports \(sent) waiting \(pickups.map { p in p.verdict.map { "\($0)" } ?? "?" })" }
    #endif
    /// How many parts are in the bags that are open.
    var openPartCount: Int { openBags?.count ?? 0 }
    /// How the camera stands, in words.
    var standing: String { (camera.stand?.camera.map { String(format: "%.0f mm, %.1f°", $0.distance, $0.tilt) } ?? "unknown") + (camera.stand?.isSure == true ? "" : ", not sure") }
    /// How the light falls on the table, in words.
    var shining: String { String(format: "level %+.2f contrast %.2f haze %+.3f, searched with %+.2f %.2f %+.3f", meter.light.level, meter.light.contrast, meter.light.haze, lighting.level, lighting.contrast, lighting.haze) }
    #endif

    // The rest is only for the version that collects: see "What the user says about it".
    #if os(macOS) && !RELEASE
    /// What the user has just reported, and may take back.
    private(set) var note: Note?
    /// How much the user has said about the table as it lies, and how far the table that they saved has come.
    private(set) var markCount = 0
    private(set) var saving = Saving.no
    private var wantsToCalibrate = Settings.value("Calibrate") ?? true
    /// Grows whenever there is something new to save.
    @ObservationIgnored private var edition = 0
    /// A clip that is still being filmed.
    @ObservationIgnored private var clip: (name: String, camera: LiveCamera, end: Task<Void, Never>)?
    /// Hands over what was said, one thing after the other, because a report may take back the one before it.
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// Somebody looks at the table in a browser.
    @ObservationIgnored var isShared = false
    #endif

    init() {
        camera.sources.onChange = { [weak self] in self?.sourcesChanged() }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: ThisApp.comesForward).map({ _ in }) { if let self, camera.state == .resting || ThisApp.losesCamera && camera.state == .missing { wake() } }
        }
    }

    // MARK: What the user does

    /// Works out the shapes of all parts of a set, and starts watching the table for them.
    func prepare(_ elements: [ManualIndex.Element]) {
        let kit = elements.map { ($0.id, $0.number, $0.quantity) }
        self.elements = Dictionary(elements.map { ($0.id, $0) }) { a, _ in a }
        openBags = nil
        forgetTable()
        finder = Task(priority: .userInitiated) { await Self.finder(kit) }
        wake()
    }

    /// Switches the camera on, or goes on where the search was.
    func wake() {
        lastStir = .now
        restart()
    }

    /// Another page is open. Everything its steps need is searched for right away, among whatever is in the `openBags`.
    func expect(_ needs: [ManualIndex.Need], openBags: Set<Int>?) {
        isLeafing = lastTurn.map { $0.duration(to: .now) < .milliseconds(400) } ?? false
        lastTurn = .now
        isPhotoSettled = false
        self.needs = needs
        // Where nothing is built, no other bag is opened.
        if !needs.isEmpty, openBags != self.openBags {
            self.openBags = openBags
            if let seen { searchAnew(seen) }
        }
        progress = Progress(total: needs.count)
        count()
        wake()
    }

    /// Lights up a piece that was picked in the manual, until it is put away.
    func look(for element: ManualIndex.Element, step: Int?, count: Int) {
        forgetNote()
        pointing?.cancel()
        // Usually the pointer has lit it up already, and it just stays.
        let new = pointed.flatMap { $0.isAbout([element], step: step) ? $0 : nil } ?? Quest([element], step: step, count: count, isPicked: true)
        new.isPicked = true
        #if RELEASE
        // Whoever asks for it now needs one that still lies there.
        new.isTouched = false
        #endif
        picked = new
        pointed = nil
        hasNews()
        // What is known already shows at once.
        show(new)
        new.phase = sureCount(new) >= new.left ? .done : .looking
        wake()
    }

    /// No piece is picked any more.
    func putAway() {
        guard picked != nil else { return }
        picked = nil
        forgetNote()
        wake()
    }

    /// The pointer rests on a piece in the manual, which lights up for that long; if there are several `elements`, it may be any of them. None
    /// at all means that the pointer has left, and a picked piece shows again.
    func point(at elements: [ManualIndex.Element], step: Int?, count: Int) {
        guard pointed?.isAbout(elements, step: step) != true else { return }
        pointing?.cancel()
        guard !elements.isEmpty, picked?.isAbout(elements, step: step) != true else {
            pointed = nil
            if let picked { show(picked) }
            return
        }
        let new = Quest(elements, step: step, count: count, isPicked: false)
        new.isKnown = !elements.allSatisfy { shapeless.contains($0.id) }
        show(new)
        if let s = seen, !s.views.isEmpty, !isUnfinished(new, s) { new.phase = .done }
        pointed = new
        lastStir = .now
        if camera.state == .resting { return wake() }
        // As long as the table has not been seen, its turn comes right after that.
        guard new.phase != .done, seen != nil, let finder else { return }
        pointing = Task(priority: .userInitiated) { if let finder = await finder.value, !Task.isCancelled { await search(for: new, finder) } }
    }

    func choose(_ source: CameraSource) {
        guard source != camera.sources.chosen || camera.feed == nil else { return }
        camera.sources.choose(source)
        close()
        wake()
    }

    /// Whatever was found before was not good enough.
    func lookAgain() {
        picked?.flashes = (0, nil)
        picked?.insistsOnFlash = true
        #if RELEASE
        picked?.isTouched = false
        #endif
        forgetTable()
        wake()
    }

    /// Another recorded sample, when those are looked through.
    func showSample(_ step: Int) {
        // What is still being measured belongs to the one before.
        survey?.cancel()
        camera.stand?.doubt()
        camera.showSample(step)
        for q in quests { q.startAnew() }
        forgetTable()
        wake()
    }

    // MARK: Following the table

    /// The table as it lies, until something changes.
    private struct Seen: Sendable {
        /// The live picture at that time.
        let glance: Glance, time = Date.now
        /// With flash if that was necessary, and in room light; the better one comes first.
        var views: [View] = []
        /// Whether the flash has been tried.
        var isFlashed = false

        var isDark: Bool { glance.brightness < 0.05 }
        var photo: View? { views.first(where: \.isFlash) }
        /// Whether little has changed since the last photo with flash, so that another one would not show more.
        var hasGoodPhoto: Bool { photo.map { glance.changes(since: $0.glance).share() < Spotter.renewal } ?? false }
    }

    private struct View: Sendable {
        let picture: Photo, isFlash: Bool, look: Look
        /// What the table looked like then. A photo with flash may be older than the rest.
        let glance: Glance

        var size: SIMD2<Float> { SIMD2(Float(picture.width), Float(picture.height)) }
    }

    /// From these shares of the picture on, the table is not the same any more, and so much is another that nobody just took or moved a few
    /// pieces: the camera or the light has changed, or the whole table was swept.
    private static let change: Float = 0.004, upheaval: Float = 0.06
    /// If less than this has changed since the last photo with flash, it is still good. A plate 2 × 3 covers about 0.3 %.
    private static let renewal: Float = 0.02

    /// Goes on with what matters most now.
    private func restart() {
        work?.cancel()
        ahead?.cancel()
        work = Task { await run() }
    }

    private func run() async {
        guard let feed = await camera.connect(), let task = finder else { return }
        guard let finder = await task.value else { obstacle = .blind; return }
        shapeless = Set(finder.parts.filter { !$0.isKnown }.map(\.id))
        await photographing?.value
        guard !Task.isCancelled else { return }
        if metering == nil {
            metering = Task { [weak self] in await self?.followLight(feed, finder) }
            film()
        }
        // Whoever leafs through the manual does not stay on every page.
        if isLeafing, quests.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        while !Task.isCancelled {
            guard await see(feed, finder) else {
                try? await Task.sleep(for: .milliseconds(300))
                restIfQuiet()
                continue
            }
            for q in quests { await hunt(q, feed, finder) }
            guard !Task.isCancelled else { return }
            // Any lower, and macOS would leave it to the slow cores.
            let rest = Task(priority: .medium) { await lookAhead(feed, finder) }
            ahead = rest
            let isClear = await follow(feed)
            rest.cancel()
            if isClear, !Task.isCancelled { await flash(feed, finder) }
        }
    }

    /// Makes sure that `seen` is the table as it is now: what is known already if nothing has changed, or else a new look at it in room light.
    private func see(_ feed: any TableFeed, _ finder: Finder) async -> Bool {
        if var s = seen, let now = camera.glance, !isOutdated(s, now.changes(since: s.glance)), !s.views.isEmpty {
            isInSight()
            if meter.light.isNotably(differentFrom: lighting, by: 2), let stand = camera.stand?.camera, let frame = feed.frame, let picture = await Self.photo(frame) {
                // Nothing has moved, but it looks different in this light.
                lighting = meter.light
                let room = await Self.look(picture, false, stand, light: lighting)
                guard !Task.isCancelled else { return false }
                s.views = s.views.filter(\.isFlash) + [View(picture: picture, isFlash: false, look: room, glance: s.glance)]
                memory.searchAgain(isFlash: false)
                seen = s
            }
            // Only the camera may turn out to stand differently.
            guard let stand = camera.stand?.camera, s.views.contains(where: { stand.isNotably(differentFrom: $0.look.scene.camera) }) else { return true }
            let room = await roomLook(s)
            for (i, v) in s.views.enumerated() { s.views[i] = View(picture: v.picture, isFlash: v.isFlash, look: v.isFlash ? await Self.look(v.picture, true, stand, room, light: v.look.light) : room ?? v.look, glance: v.glance) }
            guard !Task.isCancelled else { return false }
            searchAnew(s)
            seen = s
            return true
        }
        guard let glance = await camera.calm(), let frame = feed.frame, let picture = await Self.photo(frame), !Task.isCancelled else { return false }
        var s = Seen(glance: glance)
        if !s.isDark, await camera.isPaused(picture) {
            // What is known stays known until the picture moves again.
            if !Task.isCancelled { obstacle = .paused }
            return false
        }
        // The last photo with flash still shows whatever has not been touched since.
        var photo = seen?.photo
        if let p = photo, glance.changes(since: p.glance).share() > Self.upheaval { photo = nil }
        if let old = seen, glance.changes(since: old.glance).share() > Self.upheaval || glance.hasMoved(since: old.glance) {
            memory.forget()
            progress.isDone = false
            forgetPickups()
            isPhotoSettled = false
            photo = nil
            // If that was the camera, everything has another size now.
            survey?.cancel()
            camera.stand?.doubt()
        }
        // The first time, this is quicker than waiting for the next measurement.
        if !s.isDark { meter = await Self.measured(meter, frame, finder) }
        if meter.light.isNotably(differentFrom: lighting, by: 2) { memory.searchAgain(isFlash: false) }
        if meter.light.isNotably(differentFrom: lighting) { lighting = meter.light }
        if !s.isDark, let look = await look(picture, isFlash: false, focal: nil, finder) { s.views = [photo, View(picture: picture, isFlash: false, look: look, glance: glance)].compactMap(\.self) }
        guard !Task.isCancelled else { return false }
        memory.begin(glance)
        seen = s
        hasNews()
        if !s.views.isEmpty { isInSight() } else { obstacle = s.isDark ? .dark : await Self.isBare(picture) ? .empty : .lost }
        count()
        return true
    }

    /// Whether the table has to be looked at again after these changes. A small piece does not change much, but if one was taken, it is another table.
    private func isOutdated(_ s: Seen, _ changes: [Bool]) -> Bool { changes.share() >= Self.change || touched == s.time }

    /// Whatever was found is out of date, although the pictures are not.
    private func searchAnew(_ s: Seen) {
        memory.forget()
        progress.isDone = false
        if let photo = s.photo {
            memory.begin(photo.glance)
            memory.flash()
        }
        memory.begin(s.glance)
    }

    /// Nothing keeps the table from being searched any more.
    private func isInSight() { if let obstacle, obstacle != .blind { self.obstacle = nil } }

    /// Finds a piece, whatever that takes.
    private func hunt(_ q: Quest, _ feed: any TableFeed, _ finder: Finder) async {
        // If nobody is happy with what room light shows, there is no point in showing it again.
        if !q.insistsOnFlash || !needsFlash(q, feed) { await search(for: q, finder) }
        guard !Task.isCancelled, needsFlash(q, feed) else { return }
        // What is certain can be taken already, doubtful ones wait for the photo. Nobody's hand should be in it.
        q.lights.removeAll { $0.isThere && !$0.isSure }
        q.phase = .flashing
        if q.lights.contains(where: \.isThere), await !follow(feed, until: q) { return }
        q.flashes = (q.flashes.count + 1, seen?.glance)
        await flash(feed, finder)
        q.insistsOnFlash = false
        await search(for: q, finder)
    }

    /// Looks for a piece in the pictures there are, and lights it up.
    private func search(for q: Quest, _ finder: Finder) async {
        guard let s = seen, !s.views.isEmpty else { return }
        q.isKnown = !q.elements.allSatisfy { shapeless.contains($0.id) }
        if isUnfinished(q, s) { q.phase = .looking }
        for v in s.views {
            await search(q.elements.map(\.id), in: v, finder)
            guard !Task.isCancelled else { return }
            show(q)
        }
        q.phase = .done
    }

    /// Whether there is still something to be searched for a piece.
    private func isUnfinished(_ q: Quest, _ s: Seen) -> Bool {
        q.elements.contains { e in places(of: e.id).count(where: \.isSure) < q.left && s.views.contains { memory.errand(for: e.id, isFlash: $0.isFlash, thorough: true) != nil } }
    }

    /// Only if room light does not show enough, and not again and again while somebody is working at the table.
    private func needsFlash(_ q: Quest, _ feed: any TableFeed) -> Bool {
        guard q.isPicked, q.isKnown, usesFlash, feed.hasFlash, let s = seen, !s.views.isEmpty, !s.isFlashed, q.left > 0 else { return false }
        #if RELEASE
        // It may well be missing because somebody has just taken it.
        if q.isTouched { return false }
        #endif
        return q.insistsOnFlash || !s.hasGoodPhoto && sureCount(q) < q.left && q.flashes.count < 3 && q.flashes.last.map { s.glance.changes(since: $0).share() > Self.renewal } ?? true
    }

    /// The same for everything the open page needs, but only once for each page, and again if the pile was swept. One part that is not in sight is
    /// reason enough, and the photo then serves all the others too.
    private func needsFlash(_ feed: any TableFeed) -> Bool {
        guard !isPhotoSettled, usesFlash, feed.hasFlash, let s = seen, !s.isFlashed, !s.hasGoodPhoto else { return false }
        // Edges are sharper with the flash, which may tell how high the camera is where room light does not.
        if s.views.isEmpty { return obstacle == .lost && !needs.isEmpty }
        return needs.contains { !shapeless.contains($0.element) && isShort($0) && memory.errand(for: $0.element, isFlash: false) == nil }
    }

    /// Whether fewer of a part are sure than the open page needs.
    private func isShort(_ n: ManualIndex.Need) -> Bool { places(of: n.element).count(where: \.isSure) < n.count }

    /// The same for the open page and the pieces that somebody looks for.
    private func isShort(_ id: Int) -> Bool {
        needs.contains { $0.element == id && isShort($0) } || quests.contains { q in q.elements.contains { $0.id == id } && places(of: id).count(where: \.isSure) < q.left }
    }

    /// So many parts are searched for at the same time when nobody is waiting: while the graphics processor compares one with the whole table,
    /// the processor lays others exactly over their places.
    private static let atOnce = 4

    /// Finds all pieces of every part that the open page needs, in the best picture there is. Parts that are still missing come first.
    private func lookAhead(_ feed: any TableFeed, _ finder: Finder) async {
        await judgePickups(finder)
        guard !Task.isCancelled else { return }
        for v in seen?.views ?? [] {
            await search((needs.filter(isShort) + needs.filter { !isShort($0) }).map(\.element), in: v, finder)
            guard !Task.isCancelled else { return }
        }
        refresh()
        if !needsFlash(feed) {
            if usesFlash, seen?.views.isEmpty == false { isPhotoSettled = true }
            progress.isDone = true
        }
        if camera.stand?.isFresh == false, let v = seen?.views.first { measureAgain(v, finder) }
    }

    /// Searches a picture for some parts.
    private func search(_ parts: [Int], in v: View, _ finder: Finder) async {
        await withTaskGroup(of: Void.self) { group in
            for (i, id) in parts.enumerated() {
                if i >= Self.atOnce { await group.next(); refresh() }
                guard !Task.isCancelled else { return }
                group.addTask { await self.search(id, in: v, finder, thorough: self.isShort(id)) }
            }
            for await _ in group { refresh() }
        }
    }

    /// Searches a picture for a part. Where nothing has changed since the last time, there is nothing to be done, unless it is to be `thorough`.
    private func search(_ id: Int, in v: View, _ finder: Finder, thorough: Bool = false) async {
        guard !Task.isCancelled, let errand = memory.errand(for: id, isFlash: v.isFlash, thorough: thorough), let found = await Self.find(errand, in: v.look, expected: openBags, finder) else { return }
        // It is worth knowing even if somebody asks for something else by now, as long as it is still the same table.
        if !Task.isCancelled || memory.isCurrent(errand) { memory.learn(found.map { Place($0, in: v.size) }, from: errand) }
    }

    /// Adds a photo with flash. It serves everything that is searched for on this table, so it is taken to its end whatever is asked for next.
    private func flash(_ feed: any TableFeed, _ finder: Finder) async {
        isPhotoSettled = true
        let photo = Task {
            await takePhoto(feed, finder)
            if !Task.isCancelled { photographing = nil }
        }
        photographing = photo
        await photo.value
    }

    /// Takes a photo with flash, laid over the live picture.
    private func takePhoto(_ feed: any TableFeed, _ finder: Finder) async {
        guard var s = seen else { return }
        // Whatever comes of it, once is enough for this table.
        seen?.isFlashed = true
        s.isFlashed = true
        for isLast in [false, true] {
            guard let before = await camera.calm(), !Task.isCancelled else { return }
            #if DEBUG
            flashCount += 1
            #endif
            // During the flash, and until the camera has got over it, the live picture says nothing about the light in the room. Nothing of what
            // the light meter has collected may be left then.
            isMetering = false
            defer { meter.startAnew(); isMetering = true }
            let still = await feed.still(flash: true)
            // The camera needs a moment to get over the flash.
            guard let still, let after = await camera.calm(), let frame = feed.frame, !Task.isCancelled else { return }
            // Somebody moved something just then.
            if !isLast, after.changes(since: before).share() > 0.01 { continue }
            guard let (picture, new) = await Self.laidOver(still, frame, mapping) else { return }
            mapping = new
            // Every photo tells more precisely how the camera stands, and the first one has to do so before anything is searched in it.
            camera.stand?.isFresh = false
            if camera.stand?.isExact != true { await measure(picture, isFlash: true, focal: still.equivalentFocal, isQuick: false, finder) }
            guard !Task.isCancelled else { return }
            // Room light may show what the flash does not, and helps to tell colours apart, as long as it is still the same table.
            let changes = after.changes(since: s.glance)
            if changes.share() > 0.001 {
                // Nobody follows the table during a photo, but that must not keep anybody from taking a piece.
                updateLights(changes, isSettled: !changes.reachesIn && changes.share(outside: lights.map(\.outline)) < Self.upheaval, s)
                s = Seen(glance: after, isFlashed: true)
                if let p = await Self.photo(frame), let room = await look(p, isFlash: false, focal: nil, finder) { s.views = [View(picture: p, isFlash: false, look: room, glance: after)] }
                guard !Task.isCancelled else { return }
                memory.begin(after)
            }
            if s.views.isEmpty, camera.stand?.camera != nil, let p = await Self.photo(frame), let room = await look(p, isFlash: false, focal: nil, finder) { s.views = [View(picture: p, isFlash: false, look: room, glance: s.glance)] }
            // The photo says which of the places that room light has shown so far are right, even if the camera stands a little differently.
            let room = await roomLook(s)
            if let room, let i = s.views.firstIndex(where: { !$0.isFlash }) { s.views[i] = View(picture: s.views[i].picture, isFlash: false, look: room, glance: s.views[i].glance) }
            guard let look = await look(picture, isFlash: true, focal: still.equivalentFocal, room: room, finder), !Task.isCancelled else { return }
            s.views = [View(picture: picture, isFlash: true, look: look, glance: s.glance)] + s.views.filter { !$0.isFlash }
            memory.flash()
            seen = s
            return
        }
    }

    /// What most likely lies on the table: everything from the open bags, or at least what the open page needs.
    private var likely: Set<Int>? { openBags ?? (needs.isEmpty ? nil : Set(needs.map(\.element))) }

    /// Finds out how high the camera stands and how much it is tilted, or whether that is still as it was. Everything is searched in the size that
    /// follows from this, so it comes first.
    private func measure(_ picture: Photo, isFlash: Bool, focal: Float?, isQuick: Bool = true, _ finder: Finder) async {
        guard let stand = camera.stand else { return }
        obstacle = .measuring
        let focal = stand.camera?.focal ?? TableCamera.focal(width: picture.width, height: picture.height, equivalent: focal ?? camera.feed?.equivalentFocal ?? 26)
        let new = await Self.survey(picture, isFlash, focal, stand.camera, isTrusted: stand.isSure && !stand.isInDoubt, isQuick: isQuick, expected: likely, finder)
        // Whoever asks for something else meanwhile does not move the camera.
        if camera.stand?.source == stand.source, camera.stand?.era == stand.era { camera.stand?.set(new, isFlash: isFlash) }
    }

    /// Prepares a picture for the search, and first makes sure how the camera stands.
    private func look(_ picture: Photo, isFlash: Bool, focal: Float?, room: Look? = nil, _ finder: Finder) async -> Look? {
        if camera.stand?.camera == nil || camera.stand?.isInDoubt == true { await measure(picture, isFlash: isFlash, focal: focal, finder) }
        guard let stand = camera.stand?.camera, !Task.isCancelled else { return nil }
        // A flash photo tells itself how bright the flash was.
        return await Self.look(picture, isFlash, stand, room, light: isFlash ? await Self.light(in: picture, finder) : lighting)
    }

    /// The look in room light, seen from exactly where the camera is thought to stand now, to go with a photo with flash.
    private func roomLook(_ s: Seen) async -> Look? {
        guard let v = s.views.first(where: { !$0.isFlash }) else { return nil }
        guard let stand = camera.stand?.camera, v.look.scene.camera != stand else { return v.look }
        return await Self.look(v.picture, false, stand, light: v.look.light)
    }

    /// Keeps measuring how the light falls on the table for as long as the camera is on.
    private func followLight(_ feed: any TableFeed, _ finder: Finder) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: camera.rhythm.time(of: Rhythm.light))
            // An arm has colours of its own, and in the dark or while the camera rests there is nothing to measure.
            guard !Task.isCancelled, isMetering, let s = seen, !s.views.isEmpty, phase != .paused, let frame = feed.frame, let now = Glance(frame), !now.changes(since: s.glance).reachesIn else { continue }
            let new = await Self.measured(meter, frame, finder)
            if !Task.isCancelled, isMetering { meter = new }
        }
    }

    /// Finds out in the background exactly how the camera stands. If that makes a difference, everything is searched again.
    private func measureAgain(_ v: View, _ finder: Finder) {
        guard let known = camera.stand?.camera else { return }
        camera.stand?.isFresh = true
        survey?.cancel()
        survey = Task(priority: .utility) {
            let new = await Self.survey(v.picture, v.isFlash, known.focal, known, isQuick: false, expected: likely, finder)
            if !Task.isCancelled { camera.stand?.set(new, isFlash: v.isFlash) }
        }
    }

    /// Follows the live picture, and notices when pieces are taken. Returns true as soon as no hand is in the way of a photo with flash, if one is
    /// due: for a piece that is hunted, or for the open page. Returns false when the table needs another look first.
    private func follow(_ feed: any TableFeed, until hunted: Quest? = nil) async -> Bool {
        guard let s = seen else { return false }
        let rhythm = camera.rhythm, long = rhythm.glances(in: .seconds(6))
        var before = s.glance, calm = 0, missed = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: rhythm.time(of: Rhythm.glance))
            guard !Task.isCancelled else { return false }
            if let stand = camera.stand?.camera, let used = s.views.first?.look.scene.camera, stand.isNotably(differentFrom: used) { return false }
            if hunted == nil, !s.views.isEmpty, calm >= 2, meter.light.isNotably(differentFrom: lighting, by: 2) { return false }
            guard let now = camera.glance else {
                missed += 1
                if missed > rhythm.glances(in: .seconds(4)) { close(for: .missing); camera.sources.open(); restart(); return false }
                continue
            }
            missed = 0
            calm = now.changes(since: before).share() < 0.003 ? calm + 1 : 0
            before = now
            // An arm never keeps still for long.
            let changes = now.changes(since: s.glance), hasArm = changes.reachesIn && !changes.isAllOver && calm < long
            // Whoever takes a piece does not change much else.
            updateLights(changes, isSettled: calm >= 3 && !hasArm && changes.share(outside: lights.map(\.outline)) < Self.upheaval, s)
            if changes.share() < Self.change {
                settlePickups()
                // An arm was in the way of some lights.
                if calm == 2 { refresh() }
            }
            if let hunted {
                if hunted.left <= 0 { return false }
                if calm >= 2, !hasArm { return true }
            } else if calm >= 2, !hasArm, changes.share() < Self.change, isInView, needsFlash(feed) {
                return true
            } else if calm >= Rhythm.search / Rhythm.glance, !hasArm, isOutdated(s, changes) || s.views.isEmpty && abs(now.brightness - s.glance.brightness) > 0.03 {
                lastStir = .now
                return false
            }
            restIfQuiet()
        }
        return false
    }

    private func restIfQuiet() {
        let quiet = lastStir.duration(to: .now)
        if !Task.isCancelled, quiet > Capture.restsAfter || quiet > Capture.restsUnseenAfter && !isInView { close(for: .resting); work?.cancel() }
    }

    /// Whether anybody can see the table on a screen. If not, nobody expects a flash.
    private var isInView: Bool {
        #if os(macOS) && !RELEASE
        if isShared { return true }
        #endif
        #if DEBUG && os(macOS)
        if Tour.isWanted { return true }
        #endif
        return ThisApp.isInView
    }

    private func updateLights(_ changes: [Bool], isSettled: Bool, _ s: Seen) {
        guard let q = quest else { return }
        for i in q.lights.indices.reversed() where q.lights[i].isThere {
            let isGone = changes.isOther(within: q.lights[i].outline)
            if isGone, isSettled {
                touched = s.time
                putOut(i, of: q, s)
            } else {
                let state: Light.State = isGone ? .covered : .lit
                if q.lights[i].state != state { q.lights[i].state = state }
            }
        }
        if q.left <= 0, q.lights.contains(where: \.isThere) { q.lights.removeAll(where: \.isThere) }
    }

    // MARK: The camera comes and goes

    private func sourcesChanged() {
        // Nobody needs a camera before a manual is open.
        guard lastTurn != nil else { return }
        if camera.isGone { close(for: .missing) }
        if camera.feed == nil, camera.state != .resting { restart() }
    }

    private func close(for reason: CameraLink.State = .waking) {
        cutClip()
        survey?.cancel()
        photographing?.cancel()
        photographing = nil
        metering?.cancel()
        metering = nil
        meter = LightMeter()
        lighting = TableLight()
        camera.close(for: reason)
        mapping = nil
        forgetTable()
    }

    /// The app is about to end.
    func stop() {
        work?.cancel()
        ahead?.cancel()
        pointing?.cancel()
        close()
    }

    #if RELEASE
    /// No manual is open any more, so nobody needs the camera.
    func rest() {
        stop()
        lastTurn = nil
    }
    #endif

    private func forgetTable() {
        photographing?.cancel()
        seen = nil
        forgetPickups()
        memory.forget()
        progress = Progress(total: needs.count)
        isPhotoSettled = false
        for q in quests {
            q.lights.removeAll(where: \.isThere)
            q.phase = .looking
        }
    }

    // MARK: What is known

    private func places(of part: Int) -> [Place] { (camera.glance ?? seen?.glance).map { memory.places(of: part, now: $0) } ?? [] }

    private func sureCount(_ q: Quest) -> Int { q.element.map { places(of: $0.id).count(where: \.isSure) } ?? 0 }

    private func count() {
        guard let now = camera.glance ?? seen?.glance else { return }
        progress.found = memory.count(of: needs.map(\.element), now: now)
        countMarks(now)
    }

    /// Shows what has been learnt in the meantime.
    private func refresh() {
        count()
        if let quest, quest.phase == .done { show(quest) }
    }

    /// Lights up the places of a piece that are known. If it may be one of several parts, nothing is certain.
    private func show(_ q: Quest) {
        var all: [Place] = []
        if q.left > 0 {
            for e in q.elements {
                for p in places(of: e.id).worthShowing where !all.contains(where: { simd_distance($0.middle, p.middle) < 0.012 }) {
                    all.append(q.element != nil ? p : Place(isSure: false, outline: p.outline, middle: p.middle, match: p.match, chance: p.chance, rivals: p.rivals, wasSure: p.wasSure))
                }
            }
        }
        // Where something is just being covered or taken, following the table tells what becomes of the light.
        let changes = seen.flatMap { s in camera.glance?.changes(since: s.glance) } ?? []
        let kept = q.lights.filter { l in !l.isThere || !changes.isEmpty && changes.isOther(within: l.outline) && !all.contains { simd_distance($0.middle, l.middle) < 0.02 } }
        let new = kept + all.map { p in
            let same = q.lights.first { $0.isThere && simd_distance($0.middle, p.middle) < 0.02 }
            if same == nil { lastLight += 1 }
            return Light(id: same?.id ?? lastLight, place: p)
        }
        if new != q.lights { q.lights = new }
    }

    // MARK: Away from the main thread

    @concurrent private static func finder(_ kit: [(Int, String, Int)]) async -> Finder? { ProjectFolder.library().map { Finder(kit: kit, library: $0) } }
    /// Nothing if it was not wanted any more before it came to its end.
    @concurrent private static func find(_ errand: TableMemory.Errand, in look: Look, expected: Set<Int>?, _ finder: Finder) async -> [Finder.Find]? {
        let found = finder.find(errand.part, in: look, near: errand.cells, expected: expected)
        return Task.isCancelled ? nil : found
    }
    @concurrent private static func find(_ id: Int, at pixel: SIMD2<Float>, in look: Look, _ finder: Finder) async -> Finder.Find? { finder.find(id, at: pixel, in: look) }
    @concurrent private static func look(_ p: Photo, _ isFlash: Bool, _ camera: TableCamera, _ room: Look? = nil, light: TableLight) async -> Look { Look(p, isFlash: isFlash, camera: camera, room: room, light: light) }
    @concurrent private static func light(in flash: Photo, _ finder: Finder) async -> TableLight { finder.light(in: flash, isFlash: true) }
    @concurrent private static func measured(_ meter: LightMeter, _ frame: CVPixelBuffer, _ finder: Finder) async -> LightMeter { finder.follow(meter, frame) }
    @concurrent private static func survey(_ p: Photo, _ isFlash: Bool, _ focal: Float, _ known: TableCamera?, isTrusted: Bool = false, isQuick: Bool, expected: Set<Int>?, _ finder: Finder) async -> Survey? {
        finder.survey(p, isFlash: isFlash, focal: focal, known: known, isTrusted: isTrusted, isQuick: isQuick, expected: expected)
    }

    @concurrent private static func isBare(_ p: Photo) async -> Bool { p.isBare }

    @concurrent private static func photo(_ frame: CVPixelBuffer) async -> Photo? { Photo(frame) }

    /// The photo as the live camera would have taken it; nothing if the two do not fit.
    @concurrent private static func laidOver(_ still: Photo, _ frame: CVPixelBuffer, _ known: PhotoMapping?) async -> (picture: Photo, mapping: PhotoMapping)? {
        guard let live = Photo(frame), let mapping = PhotoMapping(photo: still, frame: live) ?? known else { return nil }
        return (still.warped(by: mapping, width: live.width, height: live.height), mapping)
    }
}

// MARK: Pieces that are taken

#if RELEASE
/// The version that is passed on shows where bricks lie, and that is all. A light goes out with its brick: nobody counts it, or asks what became
/// of it.
extension Spotter {
    private func putOut(_ i: Int, of q: Quest, _ s: Seen) {
        q.lights.remove(at: i)
        q.isTouched = true
    }

    private func judgePickups(_ finder: Finder) async {}
    private func settlePickups() {}
    private func forgetPickups() {}
}
#else
extension Spotter {
    /// A lit piece that has disappeared. The user sees at once that it was noticed; but it only counts as found if it stays away. Whoever just looks at
    /// it, or sorts the pile, puts it back.
    private struct Pickup {
        let light: Light, taking: Taking, time = ContinuousClock.now
        /// For whoever wants to know what became of it.
        let tell: (Taking.Verdict) -> Void
        /// By what the table looked like when it was last searched.
        var verdict: Taking.Verdict?
    }

    /// So long a piece has to stay away from the table to count as found.
    private static let patience = Duration.seconds(30)

    private func putOut(_ i: Int, of q: Quest, _ s: Seen) {
        q.lights[i].state = .taken
        q.takenCount += 1
        beforeTaking = s
        let light = q.lights[i]
        // If it may be one of several parts, taking it does not say which.
        guard let part = q.element?.id, let look = s.views.first(where: { !$0.isFlash })?.look else { return }
        pickups.append(Pickup(light: light, taking: Taking(of: part, from: light.place, places: memory.places(of: part, now: s.glance), before: s.glance, look: look), tell: story(of: light, q, s)))
    }

    /// Looks whether something that was picked up lies on the table again.
    private func judgePickups(_ finder: Finder) async {
        guard let s = seen, let v = s.views.first(where: { !$0.isFlash }) else { return }
        for p in pickups {
            await search(p.taking.part, in: v, finder)
            let verdict = await Self.verdict(p.taking, memory.places(of: p.taking.part, now: s.glance), s.glance, v.look)
            guard !Task.isCancelled, let i = pickups.firstIndex(where: { $0.light.id == p.light.id }) else { return }
            pickups[i].verdict = verdict
            guard verdict == .back else { continue }
            pickups.remove(at: i)
            settled(p, .back)
            // It is still to be found, unless another piece was picked in the meantime.
            for q in quests {
                guard let k = q.lights.firstIndex(where: { $0.id == p.light.id }) else { continue }
                q.lights.remove(at: k)
                q.takenCount -= 1
                show(q)
            }
        }
    }

    /// Pieces that have stayed away for long enough were found.
    private func settlePickups() {
        for p in pickups where p.verdict != nil && p.time.duration(to: .now) > Self.patience {
            pickups.removeAll { $0.light.id == p.light.id }
            if p.verdict == .gone { settled(p, .gone) }
        }
    }

    private func forgetPickups() { pickups = [] }

    private func settled(_ p: Pickup, _ verdict: Taking.Verdict) {
        #if DEBUG
        sent.append("\(verdict)")
        #endif
        p.tell(verdict)
    }

    /// The piece that was just picked up is not the right one after all.
    func rejectTaken() {
        guard let picked, let i = picked.lights.lastIndex(where: { !$0.isThere }), let s = beforeTaking ?? seen else { return }
        pickups.removeAll { $0.light.id == picked.lights[i].id }
        recordWrong(picked.lights[i], s)
        picked.lights.remove(at: i)
        picked.takenCount -= 1
        show(picked)
        wake()
    }

    @concurrent private static func verdict(_ t: Taking, _ places: [Place], _ now: Glance, _ look: Look) async -> Taking.Verdict { t.verdict(places: places, now: now, look: look) }
}
#endif

// MARK: What the user says about it

#if os(macOS) && !RELEASE
/// While calibrating, the user tells the search how it does, by clicking into the live picture. That goes to the `Storage`, with the pictures it is about.
extension Spotter {
    /// What has become of the table that the user has saved: it is on its way, it has to wait for a storage that cannot be reached, or it is there
    /// and nothing new has been said since.
    enum Saving { case no, underway, late, done }

    /// What the user has just reported, and may take back.
    struct Note: Hashable {
        let kind: Report.Kind
        /// Share of the live picture.
        let place: SIMD2<Float>
        fileprivate let answer: Int
    }

    /// Whether the user tells the search how it does. What is picked up counts in any case. Nobody is asked if there is nowhere to keep the answers.
    var isCalibrating: Bool {
        get { wantsToCalibrate && Storage.isThere }
        set { wantsToCalibrate = newValue; Settings.set(newValue, for: "Calibrate"); film() }
    }

    /// Whether there is something that the user can vouch for: marks of theirs, or lights that they have seen.
    var canSave: Bool {
        isCalibrating && Storage.depot != nil && camera.state == .live && obstacle == nil && [.no, .late].contains(saving) && (markCount > 0 || picked?.lights.contains(where: \.isThere) == true)
    }

    /// The app is about to end. Before it does, what was said has to be handed over, which this returns.
    func finish() -> Task<Void, Never>? {
        stop()
        return sending
    }

    /// The light that somebody means who points at a place in the live picture.
    func light(at place: SIMD2<Float>) -> Light? {
        lights.filter { $0.isThere && $0.isAt(place, proportion: Float(camera.proportion)) }.min { simd_distance($0.middle, place) < simd_distance($1.middle, place) }
    }

    /// The user double-clicked in the live picture: a light to say that it is right, or else the piece that was missed.
    func report(at place: SIMD2<Float>) {
        guard let picked, let part = picked.element?.id, let s = seen, [.done, .looking, .flashing].contains(phase) else { return }
        if let light = light(at: place) { return confirm(light, s) }
        record(.missed, at: place, wasSure: nil, s)
        // Until its outline is known, and if it cannot be told, a circle has to do.
        let ring = (0..<24).map { place + 0.016 * SIMD2(cos(Float($0) * .pi / 12), sin(Float($0) * .pi / 12) * Float(camera.proportion)) }
        let answer = tell(.missed, isThere: true, Place(isSure: true, outline: ring, middle: place, wasSure: nil))
        Task {
            guard let finder = await finder?.value, let v = s.views.first(where: { !s.glance.changes(since: $0.glance).isOther(within: ring) }), let f = await Self.find(part, at: place * v.size, in: v.look, finder), f.score > Self.leastFit else { return }
            memory.correct(answer, to: Place(isSure: true, outline: f.outline.map { $0 / v.size }, middle: f.middle / v.size, wasSure: nil))
            show(picked)
        }
    }

    /// Below this the outline of a piece that was pointed out would only confuse.
    private static let leastFit: Float = -3

    private func confirm(_ light: Light, _ s: Seen) {
        // Once is enough.
        guard let part = picked?.element?.id, !memory.isConfirmed(light.place, of: part) else { return }
        record(.right, light, s)
        _ = tell(.right, isThere: true, light.place)
    }

    /// The user says that a light is on another piece.
    func reject(_ light: Light) {
        guard let s = seen else { return }
        record(.wrong, light, s)
        _ = tell(.wrong, isThere: false, light.place)
    }

    /// Remembers what the user said, shows it, and offers to take it back.
    private func tell(_ kind: Report.Kind, isThere: Bool, _ place: Place) -> Int {
        guard let picked, let part = picked.element?.id, let now = camera.glance ?? seen?.glance else { return 0 }
        let sure = Place(isSure: true, outline: place.outline, middle: place.middle, wasSure: place.wasSure)
        let answer = memory.tell(sure, of: part, isThere: isThere, now: now), new = Note(kind: kind, place: place.middle, answer: answer)
        note = new
        hasNews()
        count()
        Task {
            try? await Task.sleep(for: .seconds(6))
            if note == new { note = nil }
        }
        show(picked)
        return answer
    }

    /// The last report was a slip.
    func withdrawReport() {
        guard let note, let s = seen else { return }
        memory.takeBack(note.answer)
        record(.withdrawn, at: note.place, wasSure: nil, s)
        self.note = nil
        hasNews()
        count()
        if let picked { show(picked) }
    }

    private func record(_ kind: Report.Kind, _ light: Light, _ s: Seen) { record(kind, at: light.middle, wasSure: light.place.wasSure, s) }

    private func record(_ kind: Report.Kind, at place: SIMD2<Float>, wasSure: Bool?, _ s: Seen) {
        guard let picked, let (new, photos) = report(kind, of: picked, at: place, wasSure: wasSure, s) else { return }
        var report = new
        if kind != .withdrawn { report.clip = keepClip() }
        send(report, photos)
    }

    private func send(_ report: Report, _ photos: [String: Photo]) {
        #if DEBUG
        sent.append("report " + report.kind.rawValue)
        #endif
        hand { await ReportBook.shared.add(report, photos: photos) }
    }

    private func hand(_ work: @escaping @Sendable () async -> Void) {
        sending = Task.detached(priority: .utility) { [sending] in
            await sending?.value
            await work()
        }
    }

    // MARK: Tables that the user has checked

    /// Keeps the table with everything that is marked on it, for good. The search learns more from it than from single reports.
    func save() {
        guard canSave, let depot = Storage.depot, let s = seen, let v = s.views.first else { return }
        let marks = memory.marks(with: [picked?.element?.id].compactMap(\.self), now: s.glance, in: v.size)
        let pieces = marks.compactMap { m in elements[m.part].map { CheckedTable.Piece(element: $0.number, name: $0.name, marks: m.marks) } }
        guard !pieces.isEmpty else { return }
        let table = CheckedTable(time: s.time, camera: v.look.scene.camera, pieces: pieces, changedSinceFlash: s.photo.map { s.glance.changes(since: $0.glance) })
        let name = Storage.name(at: s.time), photos = Self.pictures(s.views), current = edition
        saving = .underway
        hand { await ReportBook.shared.keep(table, as: name, photos: photos) }
        let packing = sending
        Task {
            await packing?.value
            while await !depot.finish(within: .seconds(15)) { if saving == .underway { saving = .late } }
            saving = current == edition ? .done : .no
        }
    }

    /// The table that was saved last is no longer all there is to say.
    private func hasNews() {
        edition += 1
        if saving == .done { saving = .no }
    }

    private static func pictures(_ views: [View]) -> [String: Photo] { Dictionary(views.map { ($0.isFlash ? "flash" : "live", $0.picture) }) { a, _ in a } }

    /// What there is to say about a place of a piece, and the pictures of that moment.
    private func report(_ kind: Report.Kind, of q: Quest, at place: SIMD2<Float>, wasSure: Bool?, _ s: Seen) -> (Report, photos: [String: Photo])? {
        guard let element = q.element, let size = s.views.first?.size else { return nil }
        let at = place * size, camera = s.views.first?.look.scene.camera
        let report = Report(kind: kind, element: element.number, name: element.name, step: q.step, x: Int(at.x), y: Int(at.y), wasSure: wasSure, wasPicked: q.isPicked,
                            pictures: Storage.name(at: s.time),
                            camera: camera.map { [$0.distance, $0.up.x, $0.up.y, $0.up.z] })
        // An older photo no longer shows everything as it is now.
        return (report, Self.pictures(s.views.filter { !s.glance.changes(since: $0.glance).contains(true) }))
    }

    /// How much has been said about the table as it lies.
    private func countMarks(_ now: Glance) {
        let marks = memory.answerCount(now: now)
        if marks != markCount { markCount = marks }
    }

    private func forgetNote() { note = nil }

    private func recordWrong(_ light: Light, _ s: Seen) { record(.wrong, light, s) }

    /// The report about a piece that was picked up, with the pictures of that moment. It is only sent when it is clear what became of the piece.
    private func story(of light: Light, _ q: Quest, _ s: Seen) -> (Taking.Verdict) -> Void {
        guard let (new, photos) = report(.taken, of: q, at: light.middle, wasSure: light.place.wasSure, s) else { return { _ in } }
        var report = new
        report.clip = keepClip()
        return { [weak self, report] verdict in
            var report = report
            if verdict == .back { report.kind = .moved }
            self?.send(report, photos)
        }
    }

    // MARK: Films

    /// Seconds that a clip shows before and after something has happened.
    private static let clipLength = (before: 9.0, after: 5.0)

    /// Films along while calibrating, so that a clip can show what happened before. All of it stays in memory.
    private func film() {
        if !isCalibrating { cutClip() }
        (camera.feed as? LiveCamera)?.film(isCalibrating && Storage.depot != nil)
    }

    /// Keeps a clip of what is happening right now; returns its name, or nothing if nobody films.
    private func keepClip() -> String? {
        guard isCalibrating, Storage.depot != nil, let live = camera.feed as? LiveCamera else { return nil }
        // One clip can show several things.
        if let clip { return clip.name }
        let name = Storage.name(at: .now)
        clip = (name, live, Task {
            // The film lags a little behind.
            try? await Task.sleep(for: .seconds(Self.clipLength.after + 2))
            if !Task.isCancelled { cutClip() }
        })
        return name
    }

    /// Ends the clip here and sends it, also if it was meant to go on for a little.
    private func cutClip() {
        guard let clip else { return }
        self.clip = nil
        clip.end.cancel()
        let clips = clip.camera.clip(seconds: Self.clipLength.before + Self.clipLength.after)
        hand { for await data in clips { await Storage.depot?.keep(data, as: clip.name + ".mp4", on: .recordings) } }
    }
}
#else
/// The version that is passed on and the iPad only find bricks. Nobody is told about it, and nothing is kept.
extension Spotter {
    func finish() { stop() }
    private func hasNews() {}
    private func countMarks(_ now: Glance) {}
    private func forgetNote() {}
    private func film() {}
    private func cutClip() {}
    #if !RELEASE
    private func recordWrong(_ light: Light, _ s: Seen) {}
    private func story(of light: Light, _ q: Quest, _ s: Seen) -> (Taking.Verdict) -> Void { { _ in } }
    #endif
}
#endif
