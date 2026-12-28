import AppKit
import ManualKit
import PieceFinder
import SwiftUI
import simd

/// Watches the table and knows where things lie before anybody asks. Whenever the table changes or a page is turned, it searches one still
/// picture for every part the open page needs, in the background. A picked piece therefore usually lights up at once; if it is not known yet,
/// it is searched first, and with the flash if room light does not show as many as the step needs.
@Observable
final class Spotter {
    /// How the search for the picked piece is going, or what keeps the table from being searched at all.
    enum Phase: Equatable {
        case looking
        /// Once more, with the flash.
        case flashing
        /// Finding out how the camera stands, which has to be done once.
        case measuring
        case dark
        /// The iPhone has paused its camera, and only shows a still picture.
        case paused
        /// Nothing to go by: no bricks in the picture.
        case empty
        /// The part library, which knows the shapes, is missing.
        case blind
        case done

        var isSearching: Bool { [.looking, .flashing, .measuring].contains(self) }
    }

    /// A place where the picked piece lies or may lie, lit up in the live picture.
    struct Light: Identifiable, Equatable {
        enum State { case lit, covered, taken }

        let id: Int
        let place: Place
        var state = State.lit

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

    /// What the user has just reported, and may take back.
    struct Note: Hashable {
        let kind: Report.Kind
        /// Share of the live picture.
        let place: SIMD2<Float>
        fileprivate let answer: Int
    }

    let camera = CameraLink()
    private(set) var phase = Phase.done
    private(set) var progress = Progress()
    private(set) var lights: [Light] = []
    private(set) var note: Note?
    /// Whether the part library knows what the picked piece looks like.
    private(set) var isKnown = true
    /// Pieces that disappeared from where they were lit up.
    private(set) var takenCount = 0

    /// Whether the flash may help out.
    var usesFlash = Settings.value("Flash") ?? true {
        didSet { Settings.set(usesFlash, for: "Flash"); restart() }
    }

    /// Whether the user tells the search how it does, by clicking into the live picture. What is picked up counts in any case.
    var isCalibrating = Settings.value("Calibrate") ?? true {
        didSet { Settings.set(isCalibrating, for: "Calibrate"); film() }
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

    @ObservationIgnored private var wanted: (element: ManualIndex.Element, step: Int?, count: Int)?
    /// What the open page needs.
    @ObservationIgnored private var needs: [ManualIndex.Need] = []
    @ObservationIgnored private var finder: Task<Finder?, Never>?
    @ObservationIgnored private var memory = TableMemory()
    @ObservationIgnored private var seen: Seen?
    /// Everything that follows the table, one thing after the other, and the search for what nobody has asked for yet, next to it.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var ahead: Task<Void, Never>?
    @ObservationIgnored private var survey: Task<Void, Never>?
    /// How the light falls on the table, measured all the time, and how it was when it last mattered.
    @ObservationIgnored private var meter = LightMeter()
    @ObservationIgnored private var metering: Task<Void, Never>?
    @ObservationIgnored private var isMetering = true
    @ObservationIgnored private var lighting = TableLight()
    /// The user was not happy with what room light showed.
    @ObservationIgnored private var insistsOnFlash = false
    /// Photos with flash since the piece was picked, and what the table looked like at the last one.
    @ObservationIgnored private var flashes: (count: Int, last: Glance?) = (0, nil)
    /// From photos to the live picture, which is the same for all photos of a camera.
    @ObservationIgnored private var mapping: PhotoMapping?
    @ObservationIgnored private var lastLight = 0
    /// The table before the last piece was taken.
    @ObservationIgnored private var beforeTaking: Seen?
    /// Pieces that were picked up a short time ago.
    @ObservationIgnored private var pickups: [Pickup] = []
    /// A clip that is still being filmed.
    @ObservationIgnored private var clip: (name: String, camera: LiveCamera, end: Task<Void, Never>)?
    /// Hands over what was said, one thing after the other, because a report may take back the one before it.
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// When somebody last did something, here or on the table.
    @ObservationIgnored private var lastStir = ContinuousClock.now
    #if DEBUG
    @ObservationIgnored private(set) var flashCount = 0
    /// Kinds of the reports so far, and what is thought of pieces that were picked up a short time ago.
    @ObservationIgnored private var sent: [String] = []
    var reported: String { "\(sent) waiting \(pickups.map { p in p.verdict.map { "\($0)" } ?? "?" })" }
    /// How the camera stands, in words.
    var standing: String { camera.stand?.camera.map { String(format: "%.0f mm, %.1f°", $0.distance, $0.tilt) } ?? "unknown" }
    /// How the light falls on the table, in words.
    var shining: String { String(format: "level %+.2f contrast %.2f haze %+.3f, searched with %+.2f %.2f %+.3f", meter.light.level, meter.light.contrast, meter.light.haze, lighting.level, lighting.contrast, lighting.haze) }
    #endif

    init() {
        camera.sources.onChange = { [weak self] in self?.sourcesChanged() }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification).map({ _ in }) { if self?.camera.state == .resting { self?.wake() } }
        }
    }

    // MARK: What the user does

    /// Works out the shapes of all parts of a set, and starts watching the table for them.
    func prepare(_ elements: [ManualIndex.Element]) {
        let kit = elements.map { ($0.id, $0.number, $0.quantity) }
        forgetTable()
        finder = Task(priority: .userInitiated) { await Self.finder(kit) }
        wake()
    }

    /// Switches the camera on, or goes on where the search was.
    func wake() {
        lastStir = .now
        restart()
    }

    /// Another page is open.
    func expect(_ needs: [ManualIndex.Need]) {
        self.needs = needs
        progress = Progress(total: needs.count)
        count()
        wake()
    }

    /// Lights up a piece that was picked in the manual.
    func look(for element: ManualIndex.Element, step: Int?, count: Int) {
        clear()
        wanted = (element, step, count)
        // What is known already shows at once.
        show()
        phase = sureCount >= count ? .done : .looking
        wake()
    }

    /// No piece is picked any more.
    func putAway() {
        guard wanted != nil else { return }
        clear()
        wake()
    }

    func choose(_ source: CameraSource) {
        guard source != camera.sources.chosen || camera.feed == nil else { return }
        camera.sources.choose(source)
        close()
        wake()
    }

    /// Whatever was found before was not good enough.
    func lookAgain() {
        flashes = (0, nil)
        insistsOnFlash = wanted != nil
        forgetTable()
        wake()
    }

    /// Another recorded sample, when those are looked through.
    func showSample(_ step: Int) {
        // What is still being measured belongs to the one before.
        survey?.cancel()
        camera.stand?.isFresh = false
        camera.showSample(step)
        flashes = (0, nil)
        takenCount = 0
        lights = []
        forgetTable()
        wake()
    }

    private func clear() {
        wanted = nil
        isKnown = true
        insistsOnFlash = false
        flashes = (0, nil)
        lights = []
        note = nil
        takenCount = 0
        if phase.isSearching { phase = .done }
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
    }

    private struct View: Sendable {
        let picture: Photo, isFlash: Bool, look: Look

        var size: SIMD2<Float> { SIMD2(Float(picture.width), Float(picture.height)) }
    }

    /// From these shares of the picture on, the table is not the same any more, and so much is another that nobody just took or moved a few
    /// pieces: the camera or the light has changed, or the whole table was swept.
    private static let change: Float = 0.004, upheaval: Float = 0.06

    /// Goes on with what matters most now.
    private func restart() {
        work?.cancel()
        ahead?.cancel()
        work = Task { await run() }
    }

    private func run() async {
        guard let feed = await camera.connect(), let task = finder else { return }
        guard let finder = await task.value else { phase = .blind; return }
        guard !Task.isCancelled else { return }
        if metering == nil {
            metering = Task { [weak self] in await self?.followLight(feed, finder) }
            film()
        }
        if let wanted { isKnown = finder.parts.first { $0.id == wanted.element.id }?.isKnown ?? false } else {
            // Whoever leafs through the manual does not stay on every page.
            try? await Task.sleep(for: .milliseconds(250))
        }
        while !Task.isCancelled {
            guard await see(feed, finder) else {
                try? await Task.sleep(for: .milliseconds(300))
                restIfQuiet()
                continue
            }
            await hunt(feed, finder)
            guard !Task.isCancelled else { return }
            // Any lower, and macOS would leave it to the slow cores.
            let rest = Task(priority: .medium) { await lookAhead(finder) }
            ahead = rest
            _ = await follow()
            rest.cancel()
        }
    }

    /// Makes sure that `seen` is the table as it is now: what is known already if nothing has changed, or else a new look at it in room light.
    private func see(_ feed: any TableFeed, _ finder: Finder) async -> Bool {
        if var s = seen, let now = camera.glance, now.changes(since: s.glance).share() < Self.change, !s.views.isEmpty {
            isInSight()
            if meter.light.isNotably(differentFrom: lighting, by: 2), let stand = camera.stand?.camera, let frame = feed.frame, let picture = await Self.photo(frame) {
                // Nothing has moved, but it looks different in this light.
                lighting = meter.light
                let room = await Self.look(picture, false, stand, light: lighting)
                guard !Task.isCancelled else { return false }
                s.views = s.views.filter(\.isFlash) + [View(picture: picture, isFlash: false, look: room)]
                memory.searchAgain(isFlash: false)
                seen = s
            }
            // Only the camera may turn out to stand differently.
            guard let stand = camera.stand?.camera, s.views.contains(where: { stand.isNotably(differentFrom: $0.look.scene.camera) }) else { return true }
            let room = await roomLook(s)
            for (i, v) in s.views.enumerated() { s.views[i] = View(picture: v.picture, isFlash: v.isFlash, look: v.isFlash ? await Self.look(v.picture, true, stand, room, light: v.look.light) : room ?? v.look) }
            guard !Task.isCancelled else { return false }
            memory.forget()
            memory.begin(s.glance)
            seen = s
            return true
        }
        guard let glance = await camera.calm(), let frame = feed.frame, let picture = await Self.photo(frame), !Task.isCancelled else { return false }
        var s = Seen(glance: glance)
        if !s.isDark, await camera.isPaused(picture) {
            // What is known stays known until the picture moves again.
            if !Task.isCancelled { phase = .paused }
            return false
        }
        if let old = seen, glance.changes(since: old.glance).share() > Self.upheaval {
            memory.forget()
            pickups = []
        }
        // The first time, this is quicker than waiting for the next measurement.
        if !s.isDark { meter = await Self.measured(meter, frame, finder) }
        if meter.light.isNotably(differentFrom: lighting, by: 2) { memory.searchAgain(isFlash: false) }
        if meter.light.isNotably(differentFrom: lighting) { lighting = meter.light }
        if !s.isDark, let look = await look(picture, isFlash: false, focal: nil, finder) { s.views = [View(picture: picture, isFlash: false, look: look)] }
        guard !Task.isCancelled else { return false }
        memory.begin(glance)
        seen = s
        if s.views.isEmpty { phase = s.isDark ? .dark : .empty } else { isInSight() }
        count()
        return true
    }

    /// Nothing keeps the table from being searched any more.
    private func isInSight() { if [.dark, .paused, .empty, .measuring].contains(phase) { phase = wanted == nil ? .done : .looking } }

    /// Finds the picked piece, whatever that takes.
    private func hunt(_ feed: any TableFeed, _ finder: Finder) async {
        guard let wanted, let s = seen, !s.views.isEmpty else { return }
        guard isKnown else { phase = .done; return }
        let id = wanted.element.id
        if !insistsOnFlash || !usesFlash || !feed.hasFlash {
            if sureCount < left, s.views.contains(where: { memory.errand(for: id, isFlash: $0.isFlash) != nil }) { phase = .looking }
            for v in s.views { await search(id, left, in: v, finder) }
            guard !Task.isCancelled else { return }
            show()
        }
        if needsFlash(feed) {
            // What is certain can be taken already, doubtful ones wait for the photo. Nobody's hand should be in it.
            lights.removeAll { $0.state != .taken && !$0.isSure }
            phase = .flashing
            if lights.contains(where: { $0.state != .taken }), await !follow(untilCalm: true) { return }
            await flash(feed, finder)
            for v in seen?.views ?? [] { await search(id, left, in: v, finder) }
            guard !Task.isCancelled else { return }
            show()
        }
        insistsOnFlash = false
        phase = .done
    }

    /// Only if room light does not show enough, and not again and again while somebody is working at the table.
    private func needsFlash(_ feed: any TableFeed) -> Bool {
        guard usesFlash, feed.hasFlash, let s = seen, !s.isFlashed, left > 0 else { return false }
        return insistsOnFlash || sureCount < left && flashes.count < 3 && flashes.last.map { s.glance.changes(since: $0).share() > 0.02 } ?? true
    }

    /// So many parts are searched for at the same time when nobody is waiting: while the graphics processor compares one with the whole table,
    /// the processor lays others exactly over their places.
    private static let atOnce = 4

    /// Goes through whatever else the open page needs, while nobody is waiting for it: first everything in the best picture, then what is
    /// missing in the other one.
    private func lookAhead(_ finder: Finder) async {
        await judgePickups(finder)
        guard !Task.isCancelled else { return }
        for v in seen?.views ?? [] {
            await withTaskGroup(of: Void.self) { group in
                for (i, n) in needs.filter({ $0.element != wanted?.element.id }).enumerated() {
                    if i >= Self.atOnce { await group.next(); count() }
                    guard !Task.isCancelled else { return }
                    group.addTask { await self.search(n.element, n.count, in: v, finder) }
                }
                for await _ in group { count() }
            }
            guard !Task.isCancelled else { return }
        }
        count()
        progress.isDone = true
        // The camera may have been moved since it was last measured.
        if camera.stand?.isFresh == false, let v = seen?.views.first { measure(v, finder) }
    }

    /// Searches a picture for a part, unless as many places are sure as are needed. Where nothing has changed since the last time, there is
    /// nothing to be done.
    private func search(_ id: Int, _ count: Int, in v: View, _ finder: Finder) async {
        guard !Task.isCancelled, places(of: id).count(where: \.isSure) < count, let errand = memory.errand(for: id, isFlash: v.isFlash) else { return }
        // Some to choose from are nice to have; all of them would take much longer.
        let enough = count + 2, found = await Self.find(errand, in: v.look, enough: enough, finder).map { Place($0, in: v.size) }
        guard !Task.isCancelled else { return }
        memory.learn(found, from: errand, isComplete: found.count(where: \.isSure) < enough)
    }

    /// Adds a photo with flash, laid over the live picture.
    private func flash(_ feed: any TableFeed, _ finder: Finder) async {
        guard var s = seen else { return }
        // Whatever comes of it, once is enough for this table.
        seen?.isFlashed = true
        s.isFlashed = true
        flashes = (flashes.count + 1, s.glance)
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
            // Every photo tells more precisely how the camera stands.
            camera.stand?.isFresh = false
            // Room light may show what the flash does not, and helps to tell colours apart, as long as it is still the same table.
            if after.changes(since: s.glance).share() > 0.001 {
                s = Seen(glance: after, isFlashed: true)
                if let p = await Self.photo(frame), let room = await look(p, isFlash: false, focal: nil, finder) { s.views = [View(picture: p, isFlash: false, look: room)] }
                guard !Task.isCancelled else { return }
                memory.begin(after)
            }
            guard let look = await look(picture, isFlash: true, focal: still.equivalentFocal, room: await roomLook(s), finder), !Task.isCancelled else { return }
            s.views.insert(View(picture: picture, isFlash: true, look: look), at: 0)
            seen = s
            return
        }
    }

    /// Prepares a picture for the search, and first finds out how the camera stands if that is not known yet.
    private func look(_ picture: Photo, isFlash: Bool, focal: Float?, room: Look? = nil, _ finder: Finder) async -> Look? {
        if camera.stand?.camera == nil {
            phase = .measuring
            let focal = TableCamera.focal(width: picture.width, height: picture.height, equivalent: focal ?? 26)
            guard let new = await Self.survey(picture, isFlash, focal, nil, finder) else { return nil }
            camera.stand?.set(new)
        }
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

    /// Finds out in the background whether the camera still stands as it did. If not, everything is searched again.
    private func measure(_ v: View, _ finder: Finder) {
        guard let known = camera.stand?.camera else { return }
        camera.stand?.isFresh = true
        survey?.cancel()
        survey = Task(priority: .utility) {
            guard let new = await Self.survey(v.picture, v.isFlash, known.focal, known, finder), !Task.isCancelled else { return }
            camera.stand?.set(new)
        }
    }

    /// Follows the live picture, and notices when pieces are taken. Returns when the table needs another look, or with `untilCalm` as soon as
    /// no hand is in the way of a photo, which is when it returns true.
    private func follow(untilCalm: Bool = false) async -> Bool {
        guard let s = seen else { return false }
        let rhythm = camera.rhythm, long = rhythm.glances(in: .seconds(6))
        var before = s.glance, calm = 0, missed = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: rhythm.time(of: Rhythm.glance))
            guard !Task.isCancelled else { return false }
            if let stand = camera.stand?.camera, let used = s.views.first?.look.scene.camera, stand.isNotably(differentFrom: used) { return false }
            if !untilCalm, !s.views.isEmpty, calm >= 2, meter.light.isNotably(differentFrom: lighting, by: 2) { return false }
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
            if changes.share() < Self.change { settlePickups() }
            if untilCalm {
                if left <= 0 { return false }
                if calm >= 2, !hasArm { return true }
            } else if calm >= Rhythm.search / Rhythm.glance, !hasArm, changes.share() >= Self.change || s.views.isEmpty && abs(now.brightness - s.glance.brightness) > 0.03 {
                lastStir = .now
                return false
            }
            restIfQuiet()
        }
        return false
    }

    private func restIfQuiet() {
        let quiet = lastStir.duration(to: .now)
        if !Task.isCancelled, quiet > Capture.restsAfter || quiet > Capture.restsUnseenAfter && !NSApp.occlusionState.contains(.visible) { close(for: .resting); work?.cancel() }
    }

    private func updateLights(_ changes: [Bool], isSettled: Bool, _ s: Seen) {
        for i in lights.indices where lights[i].state != .taken {
            let isGone = changes.isOther(within: lights[i].outline)
            if isGone, isSettled {
                lights[i].state = .taken
                takenCount += 1
                beforeTaking = s
                pickedUp(lights[i], s)
            } else {
                let state: Light.State = isGone ? .covered : .lit
                if lights[i].state != state { lights[i].state = state }
            }
        }
        if takenCount > 0, left <= 0, lights.contains(where: { $0.state != .taken }) { lights.removeAll { $0.state != .taken } }
    }

    // MARK: Pieces that were picked up

    /// A lit piece that has disappeared. The user sees at once that it was noticed; but the search only learns from it if the piece stays away.
    /// Whoever just looks at it, or sorts the pile, puts it back.
    private struct Pickup {
        let light: Light, taking: Taking, report: Report, photos: [String: Photo], time = ContinuousClock.now
        /// By what the table looked like when it was last searched.
        var verdict: Taking.Verdict?
    }

    /// So long a piece has to stay away from the table to count as found.
    private static let patience = Duration.seconds(30)

    private func pickedUp(_ light: Light, _ s: Seen) {
        guard let part = wanted?.element.id, let look = s.views.first(where: { !$0.isFlash })?.look, let (new, photos) = report(.taken, at: light.middle, wasSure: light.place.wasSure, s) else { return }
        var report = new
        report.clip = keepClip()
        pickups.append(Pickup(light: light, taking: Taking(of: part, from: light.place, places: memory.places(of: part, now: s.glance), before: s.glance, look: look), report: report, photos: photos))
    }

    /// Looks whether something that was picked up lies on the table again.
    private func judgePickups(_ finder: Finder) async {
        guard let s = seen, let v = s.views.first(where: { !$0.isFlash }) else { return }
        for p in pickups {
            await search(p.taking.part, 1000, in: v, finder)
            let verdict = await Self.verdict(p.taking, memory.places(of: p.taking.part, now: s.glance), s.glance, v.look)
            guard !Task.isCancelled, let i = pickups.firstIndex(where: { $0.light.id == p.light.id }) else { return }
            pickups[i].verdict = verdict
            guard verdict == .back else { continue }
            pickups.remove(at: i)
            var report = p.report
            report.kind = .moved
            send(report, p.photos)
            // It is still to be found, unless another piece was picked in the meantime.
            if let k = lights.firstIndex(where: { $0.id == p.light.id }) {
                lights.remove(at: k)
                takenCount -= 1
                show()
            }
        }
    }

    /// Learns from the pieces that have stayed away for long enough.
    private func settlePickups() {
        for p in pickups where p.verdict != nil && p.time.duration(to: .now) > Self.patience {
            pickups.removeAll { $0.light.id == p.light.id }
            if p.verdict == .gone { send(p.report, p.photos) }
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

    private func sourcesChanged() {
        if camera.isGone { close(for: .missing) }
        if camera.feed == nil, camera.state != .resting { restart() }
    }

    private func close(for reason: CameraLink.State = .waking) {
        cutClip()
        survey?.cancel()
        metering?.cancel()
        metering = nil
        meter = LightMeter()
        lighting = TableLight()
        camera.close(for: reason)
        mapping = nil
        forgetTable()
    }

    /// The app is about to end. Before it does, what was said has to be handed over, which this returns.
    func stop() -> Task<Void, Never>? {
        work?.cancel()
        ahead?.cancel()
        close()
        return sending
    }

    private func forgetTable() {
        seen = nil
        pickups = []
        memory.forget()
        progress = Progress(total: needs.count)
        lights.removeAll { $0.state != .taken }
        if wanted != nil { phase = .looking }
    }

    // MARK: What is known

    /// How many are still to be found.
    private var left: Int { (wanted?.count ?? 0) - takenCount }

    private func places(of part: Int) -> [Place] { (camera.glance ?? seen?.glance).map { memory.places(of: part, now: $0) } ?? [] }

    private var sureCount: Int { wanted.map { places(of: $0.element.id).count(where: \.isSure) } ?? 0 }

    private func count() {
        guard let now = camera.glance ?? seen?.glance else { return }
        progress.found = memory.count(of: needs.map(\.element), now: now)
    }

    /// Lights up the places of the picked piece that are known.
    private func show() {
        guard let wanted else { lights = []; return }
        let new: [Light] = left <= 0 ? [] : places(of: wanted.element.id).worthShowing.map { p in
            let same = lights.first { $0.state != .taken && simd_distance($0.middle, p.middle) < 0.02 }
            if same == nil { lastLight += 1 }
            return Light(id: same?.id ?? lastLight, place: p)
        }
        lights = lights.filter { $0.state == .taken } + new
    }

    // MARK: What the user says about it

    /// The light that somebody means who points at a place in the live picture.
    func light(at place: SIMD2<Float>) -> Light? {
        lights.filter { $0.state != .taken && $0.isAt(place, proportion: Float(camera.proportion)) }.min { simd_distance($0.middle, place) < simd_distance($1.middle, place) }
    }

    /// The user double-clicked in the live picture: a light to say that it is right, or else the piece that was missed.
    func report(at place: SIMD2<Float>) {
        guard let wanted, let s = seen, [.done, .looking, .flashing].contains(phase) else { return }
        if let light = light(at: place) { return confirm(light, s) }
        record(.missed, at: place, wasSure: nil, s)
        // Until its outline is known, and if it cannot be told, a circle has to do.
        let ring = (0..<24).map { place + 0.016 * SIMD2(cos(Float($0) * .pi / 12), sin(Float($0) * .pi / 12) * Float(camera.proportion)) }
        let answer = tell(.missed, isThere: true, Place(isSure: true, outline: ring, middle: place, wasSure: nil))
        Task {
            guard let finder = await finder?.value, let v = s.views.first, let f = await Self.find(wanted.element.id, at: place * v.size, in: v.look, finder), f.score > Self.leastFit else { return }
            memory.correct(answer, to: Place(isSure: true, outline: f.outline.map { $0 / v.size }, middle: f.middle / v.size, wasSure: nil))
            show()
        }
    }

    /// Below this the outline of a piece that was pointed out would only confuse.
    private static let leastFit: Float = -3

    private func confirm(_ light: Light, _ s: Seen) {
        // Once is enough.
        guard let wanted, !memory.isConfirmed(light.place, of: wanted.element.id) else { return }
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
        guard let wanted, let now = camera.glance ?? seen?.glance else { return 0 }
        let sure = Place(isSure: true, outline: place.outline, middle: place.middle, wasSure: place.wasSure)
        let answer = memory.tell(sure, of: wanted.element.id, isThere: isThere, now: now), new = Note(kind: kind, place: place.middle, answer: answer)
        note = new
        Task {
            try? await Task.sleep(for: .seconds(6))
            if note == new { note = nil }
        }
        show()
        return answer
    }

    /// The last report was a slip.
    func withdrawReport() {
        guard let note, let s = seen else { return }
        memory.takeBack(note.answer)
        record(.withdrawn, at: note.place, wasSure: nil, s)
        self.note = nil
        show()
    }

    /// The piece that was just picked up is not the right one after all.
    func rejectTaken() {
        guard let i = lights.lastIndex(where: { $0.state == .taken }), let s = beforeTaking ?? seen else { return }
        pickups.removeAll { $0.light.id == lights[i].id }
        record(.wrong, lights[i], s)
        lights.remove(at: i)
        takenCount -= 1
        show()
        wake()
    }

    private func record(_ kind: Report.Kind, _ light: Light, _ s: Seen) { record(kind, at: light.middle, wasSure: light.place.wasSure, s) }

    private func record(_ kind: Report.Kind, at place: SIMD2<Float>, wasSure: Bool?, _ s: Seen) {
        guard let (new, photos) = report(kind, at: place, wasSure: wasSure, s) else { return }
        var report = new
        if kind != .withdrawn { report.clip = keepClip() }
        send(report, photos)
    }

    private func send(_ report: Report, _ photos: [String: Photo]) {
        #if DEBUG
        sent.append(report.kind.rawValue)
        #endif
        hand { await ReportBook.shared.add(report, photos: photos) }
    }

    private func hand(_ work: @escaping @Sendable () async -> Void) {
        sending = Task.detached(priority: .utility) { [sending] in
            await sending?.value
            await work()
        }
    }

    /// What there is to say about a place of the picked piece, and the pictures of that moment.
    private func report(_ kind: Report.Kind, at place: SIMD2<Float>, wasSure: Bool?, _ s: Seen) -> (Report, photos: [String: Photo])? {
        guard let wanted, let size = s.views.first?.size else { return nil }
        let at = place * size, camera = s.views.first?.look.scene.camera
        let report = Report(kind: kind, element: wanted.element.number, name: wanted.element.name, step: wanted.step, x: Int(at.x), y: Int(at.y), wasSure: wasSure,
                            pictures: Storage.name(at: s.time),
                            camera: camera.map { [$0.distance, $0.up.x, $0.up.y, $0.up.z] })
        return (report, Dictionary(s.views.map { ($0.isFlash ? "flash" : "live", $0.picture) }) { a, _ in a })
    }

    // MARK: Away from the main thread

    @concurrent private static func finder(_ kit: [(Int, String, Int)]) async -> Finder? { ProjectFolder.library().map { Finder(kit: kit, library: $0) } }
    @concurrent private static func find(_ errand: TableMemory.Errand, in look: Look, enough: Int, _ finder: Finder) async -> [Finder.Find] { finder.find(errand.part, in: look, near: errand.cells, enough: enough) }
    @concurrent private static func find(_ id: Int, at pixel: SIMD2<Float>, in look: Look, _ finder: Finder) async -> Finder.Find? { finder.find(id, at: pixel, in: look) }
    @concurrent private static func look(_ p: Photo, _ isFlash: Bool, _ camera: TableCamera, _ room: Look? = nil, light: TableLight) async -> Look { Look(p, isFlash: isFlash, camera: camera, room: room, light: light) }
    @concurrent private static func light(in flash: Photo, _ finder: Finder) async -> TableLight { finder.light(in: flash, isFlash: true) }
    @concurrent private static func measured(_ meter: LightMeter, _ frame: CVPixelBuffer, _ finder: Finder) async -> LightMeter { finder.follow(meter, frame) }
    @concurrent private static func survey(_ p: Photo, _ isFlash: Bool, _ focal: Float, _ known: TableCamera?, _ finder: Finder) async -> TableCamera? { finder.survey(p, isFlash: isFlash, focal: focal, known: known) }

    @concurrent private static func verdict(_ t: Taking, _ places: [Place], _ now: Glance, _ look: Look) async -> Taking.Verdict { t.verdict(places: places, now: now, look: look) }

    @concurrent private static func photo(_ frame: CVPixelBuffer) async -> Photo? { Photo(frame) }

    /// The photo as the live camera would have taken it; nothing if the two do not fit.
    @concurrent private static func laidOver(_ still: Photo, _ frame: CVPixelBuffer, _ known: PhotoMapping?) async -> (picture: Photo, mapping: PhotoMapping)? {
        guard let live = Photo(frame), let mapping = PhotoMapping(photo: still, frame: live) ?? known else { return nil }
        return (still.warped(by: mapping, width: live.width, height: live.height), mapping)
    }
}
