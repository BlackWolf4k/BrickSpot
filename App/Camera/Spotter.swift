import AVFoundation
import ManualKit
import PieceFinder
import SwiftUI

/// Looks for the picked piece on the table and lights it up: searches one still picture for this one part, and then only glances at the live
/// picture to notice when pieces are taken or moved. The flash is only used when room light does not show as many as the step needs.
@Observable
final class Spotter {
    enum Phase: Equatable {
        /// Nobody has said yet which camera to use.
        case choosing
        /// The chosen camera is not connected, or macOS keeps it from the app.
        case missing, refused
        case waking
        case looking
        /// Once more, with the flash.
        case flashing
        /// Finding out how the camera stands, which has to be done once.
        case measuring
        case dark
        /// Nothing to go by: no bricks in the picture.
        case empty
        /// The part library, which knows the shapes, is missing.
        case blind
        case done

        var isSearching: Bool { [.looking, .flashing, .measuring].contains(self) }
    }

    /// A place where the piece lies or may lie.
    struct Light: Identifiable, Equatable {
        enum State { case lit, covered, taken }

        let id: Int
        let isSure: Bool
        /// Shares of the live picture, from its top left.
        let outline: [SIMD2<Float>], middle: SIMD2<Float>
        /// Elements that look the same the way it lies.
        let rivals: [Int]
        /// Whether the search was sure of it; nothing if it missed the piece and the user pointed it out.
        let wasSure: Bool?
        var state = State.lit

        /// Whether somebody who points there means this light. `proportion` is the width of the picture for a height of 1.
        func isAt(_ p: SIMD2<Float>, proportion: Float) -> Bool {
            let k = SIMD2(1, 1 / proportion), size = outline.map { simd_distance($0 * k, middle * k) }.max() ?? 0
            var isIn = false, b = outline.last ?? .zero
            for a in outline { if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isIn.toggle() }; b = a }
            return isIn || simd_distance(p * k, middle * k) < max(0.008, size * 0.5)
        }
    }

    /// What the user has just reported, and may take back.
    struct Note: Hashable {
        let kind: Report.Kind
        /// Share of the live picture.
        let place: SIMD2<Float>
        fileprivate let number: Int
    }

    let sources = CameraSources()
    private(set) var phase = Phase.waking
    private(set) var lights: [Light] = []
    private(set) var note: Note?
    private(set) var feed: (any TableFeed)?
    /// Width of the live picture for a height of 1.
    private(set) var proportion: CGFloat = 4 / 3
    /// Whether the part library knows what the piece looks like.
    private(set) var isKnown = true
    /// Pieces that disappeared from where they were lit up.
    private(set) var takenCount = 0

    /// Whether the flash may help out.
    var usesFlash = Settings.value("Flash") ?? true {
        didSet { Settings.set(usesFlash, for: "Flash"); startOver() }
    }
    /// Quarter turns, for whoever sits on another side of the table than the camera thinks.
    private(set) var turns = 0

    @ObservationIgnored private var wanted: (element: ManualIndex.Element, step: Int?, count: Int)?
    @ObservationIgnored private var finder: Task<Finder?, Never>?
    @ObservationIgnored private var seen: Seen?
    /// The user was not happy with what room light showed.
    @ObservationIgnored private var insistsOnFlash = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var survey: Task<Void, Never>?
    /// Lets the camera rest after a while.
    @ObservationIgnored private var nap: Task<Void, Never>?
    /// Id of the source that `feed` belongs to.
    @ObservationIgnored private var opened: String?
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var stand: Stand?
    /// From photos to the live picture, which is the same for all photos of a camera.
    @ObservationIgnored private var mapping: PhotoMapping?
    @ObservationIgnored private var lastLight = 0
    @ObservationIgnored private var lastNote = 0
    /// What the user said about places on the table.
    @ObservationIgnored private var answers: [Answer] = []
    #if DEBUG
    @ObservationIgnored private(set) var flashCount = 0
    /// How the camera stands, in words.
    var standing: String { stand?.camera.map { String(format: "%.0f mm, %.1f°", $0.distance, $0.tilt) } ?? "unknown" }
    #endif

    init() { sources.onChange = { [weak self] in self?.sourcesChanged() } }

    /// Works out the shapes of all parts of a set, so that the first search does not have to wait for them.
    func prepare(_ elements: [ManualIndex.Element]) {
        let kit = elements.map { ($0.id, $0.number, $0.quantity) }
        seen = nil
        finder = Task(priority: .utility) { await Self.finder(kit) }
    }

    // MARK: What the user does

    func look(for element: ManualIndex.Element, step: Int?, count: Int) {
        wanted = (element, step, count)
        insistsOnFlash = false
        begin()
    }

    /// The manual is in front again. The camera stays ready for the next piece for a while.
    func rest() {
        work?.cancel()
        wanted = nil
        lights = []
        note = nil
        nap = Task {
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { close() }
        }
    }

    func choose(_ source: CameraSource) {
        guard source != sources.chosen || feed == nil else { return }
        sources.choose(source)
        close()
        begin()
    }

    /// Whatever was found before was not good enough.
    func lookAgain() {
        insistsOnFlash = true
        startOver()
    }

    func startOver() {
        seen = nil
        if wanted != nil { begin() }
    }

    func turnPicture() {
        turns = (turns + 1) % 4
        if let id = opened { Settings.set(turns, for: "Turns \(id)") }
    }

    /// Another recorded sample, when those are looked through.
    func showSample(_ step: Int) {
        guard let samples = feed as? SampleFeed else { return }
        samples.show(samples.position + step)
        sampleNumber = samples.position
        startOver()
    }

    /// Which recorded sample is showing, and how many there are.
    var sample: (number: Int, count: Int)? { (feed as? SampleFeed).map { (sampleNumber + 1, $0.names.count) } }
    private var sampleNumber = 0

    // MARK: The camera

    private func begin() {
        nap?.cancel()
        work?.cancel()
        lights = []
        note = nil
        takenCount = 0
        if phase != .choosing { phase = feed == nil ? .waking : .looking }
        work = Task { await run() }
    }

    private func close() {
        survey?.cancel()
        feed?.stop()
        feed = nil
        opened = nil
        isAwake = false
        seen = nil
        mapping = nil
        stand = nil
    }

    private func sourcesChanged() {
        if let id = opened, !sources.all.contains(where: { $0.id == id }) { close() }
        if wanted != nil, feed == nil { begin() }
    }

    /// Makes sure that the chosen camera is running; otherwise `phase` says what is in the way.
    private func connect() async -> (any TableFeed)? {
        sources.open()
        guard sources.isDecided else { phase = .choosing; return nil }
        if feed == nil { phase = .waking }
        // An iPhone only shows up a moment after the first look for cameras.
        for _ in 0..<30 where sources.chosen == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return nil }
        guard let source = sources.chosen else { phase = .missing; return nil }
        if opened != source.id || feed == nil {
            close()
            if source.kind == .samples { feed = SampleFeed() } else {
                guard await AVCaptureDevice.requestAccess(for: .video) else { phase = .refused; return nil }
                feed = sources.device(for: source).flatMap { try? LiveCamera(device: $0) }
            }
            opened = source.id
            turns = Settings.value("Turns \(source.id)") ?? 0
            stand = Stand(source: source.id)
            sampleNumber = 0
        }
        guard let feed else { phase = .missing; return nil }
        if !isAwake {
            // The picture has to be on screen before the camera starts, or it stays black.
            for _ in 0..<40 where feed.layer.superlayer == nil { try? await Task.sleep(for: .milliseconds(25)) }
            await feed.start()
            isAwake = true
        }
        for _ in 0..<150 where feed.frame == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return nil }
        guard let frame = feed.frame else { close(); phase = .missing; return nil }
        proportion = CGFloat(CVPixelBufferGetWidth(frame)) / CGFloat(CVPixelBufferGetHeight(frame))
        return feed
    }

    // MARK: The search

    /// The pieces as they lie, until something changes.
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
        /// What was found so far, by element.
        var found: [Int: [Finder.Find]] = [:]

        var size: SIMD2<Float> { SIMD2(Float(picture.width), Float(picture.height)) }
    }

    private func run() async {
        guard let feed = await connect(), let wanted, let task = finder else { return }
        guard let finder = await task.value else { phase = .blind; return }
        guard !Task.isCancelled else { return }
        isKnown = finder.parts.first { $0.id == wanted.element.id }?.isKnown ?? false
        guard isKnown else { phase = .done; return }
        while !Task.isCancelled {
            if phase != .dark, phase != .empty { phase = .looking }
            guard var s = await see(feed, finder) else { try? await Task.sleep(for: .milliseconds(500)); continue }
            let left = wanted.count - takenCount
            var found = places(of: wanted.element.id, in: s, feed)
            for i in s.views.indices where s.views[i].found[wanted.element.id] == nil && found.count(where: \.isSure) < left {
                s.views[i].found[wanted.element.id] = await Self.find(wanted.element.id, in: s.views[i].look, finder)
                found = places(of: wanted.element.id, in: s, feed)
            }
            guard !Task.isCancelled else { return }
            seen = s
            show(found, left: left)
            if !s.isFlashed, usesFlash, feed.hasFlash, left > 0, insistsOnFlash || lights.count(where: \.isSure) < left {
                // What is certain can be taken already, doubtful ones wait for the photo. Nobody's hand should be in it.
                lights.removeAll { !$0.isSure }
                phase = .flashing
                if !lights.isEmpty, await !watch(feed, s, wanted.count, untilCalm: true) { continue }
                s = await flashed(s, feed, finder)
                guard !Task.isCancelled else { return }
                seen = s
                insistsOnFlash = false
            } else if s.views.isEmpty {
                phase = s.isDark ? .dark : .empty
                await change(feed)
                seen = nil
            } else {
                insistsOnFlash = false
                phase = .done
                if stand?.isFresh == false, let v = s.views.first(where: \.isFlash) { measure(v, finder) }
                _ = await watch(feed, s, wanted.count)
            }
        }
    }

    /// What is on the table: what is known already if nothing has changed, or else a new look at it in room light, if there is any.
    private func see(_ feed: any TableFeed, _ finder: Finder) async -> Seen? {
        if var s = seen, let now = feed.frame.flatMap(Glance.init), now.changes(since: s.glance).share() < 0.02 {
            // Only the camera may turn out to stand differently.
            if let camera = stand?.camera {
                for (i, v) in s.views.enumerated() where camera.isNotably(differentFrom: v.look.scene.camera) { s.views[i] = View(picture: v.picture, isFlash: v.isFlash, look: await Self.look(v.picture, v.isFlash, camera)) }
            }
            return Task.isCancelled ? nil : s
        }
        guard let glance = await calm(feed), let frame = feed.frame, !Task.isCancelled else { return nil }
        var s = Seen(glance: glance)
        if !s.isDark, let picture = await Self.photo(frame), let look = await look(picture, isFlash: false, focal: nil, finder) { s.views = [View(picture: picture, isFlash: false, look: look)] }
        return Task.isCancelled ? nil : s
    }

    /// Adds a photo with flash, laid over the live picture.
    private func flashed(_ old: Seen, _ feed: any TableFeed, _ finder: Finder) async -> Seen {
        var s = old
        s.isFlashed = true
        for isLast in [false, true] {
            guard let before = await calm(feed), !Task.isCancelled else { return s }
            #if DEBUG
            flashCount += 1
            #endif
            let still = await feed.still(flash: true)
            // The camera needs a moment to get over the flash.
            guard let still, let after = await calm(feed), let frame = feed.frame, !Task.isCancelled else { return s }
            // Somebody moved something just then.
            if !isLast, after.changes(since: before).share() > 0.01 { continue }
            guard let (picture, new) = await Self.laidOver(still, frame, mapping) else { return s }
            mapping = new
            // The camera may have been moved a little, and every photo tells its place more precisely. In room light that takes too long to do it often.
            stand?.isFresh = false
            guard let look = await look(picture, isFlash: true, focal: still.equivalentFocal, finder) else { return s }
            // Room light may show what the flash does not, as long as it is still the same table.
            if after.changes(since: s.glance).share() > 0.001 { s = Seen(glance: after, isFlashed: true) }
            s.views.insert(View(picture: picture, isFlash: true, look: look), at: 0)
            return s
        }
        return s
    }

    /// Prepares a picture for the search, and first finds out how the camera stands if that is not known yet.
    private func look(_ picture: Photo, isFlash: Bool, focal: Float?, _ finder: Finder) async -> Look? {
        if stand?.camera == nil {
            phase = .measuring
            let focal = TableCamera.focal(width: picture.width, height: picture.height, equivalent: focal ?? 26)
            guard let camera = await Self.survey(picture, isFlash, focal, nil, finder) else { return nil }
            stand?.set(camera)
        }
        guard let camera = stand?.camera, !Task.isCancelled else { return nil }
        return await Self.look(picture, isFlash, camera)
    }

    /// Waits until nothing moves in the live picture, but not forever.
    private func calm(_ feed: any TableFeed) async -> Glance? {
        var last = feed.frame.flatMap(Glance.init), still = 0
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return nil }
            guard let now = feed.frame.flatMap(Glance.init) else { continue }
            still = last.map { now.changes(since: $0).share() < 0.003 && abs(now.brightness - $0.brightness) < 0.01 } ?? false ? still + 1 : 0
            last = now
            if still >= 3 { break }
        }
        return last
    }

    /// Waits until the live picture is another one. A useless photo must not be repeated over and over, flash and all.
    private func change(_ feed: any TableFeed) async {
        guard let first = feed.frame.flatMap(Glance.init) else { try? await Task.sleep(for: .seconds(1)); return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if let now = feed.frame.flatMap(Glance.init), now.changes(since: first).share() > 0.02 || abs(now.brightness - first.brightness) > 0.03 { return }
        }
    }

    /// Finds out in the background whether the camera still stands as it did, and has the search repeated if not.
    private func measure(_ s: View, _ finder: Finder) {
        guard let known = stand?.camera else { return }
        stand?.isFresh = true
        survey?.cancel()
        survey = Task(priority: .utility) {
            guard let new = await Self.survey(s.picture, s.isFlash, known.focal, known, finder), !Task.isCancelled else { return }
            stand?.set(new)
        }
    }

    /// Where a piece lies or may lie, in shares of the picture.
    private struct Place { let isSure: Bool, outline: [SIMD2<Float>], middle: SIMD2<Float>, rivals: [Int], wasSure: Bool? }

    /// Where a piece lies according to what was found so far and what the user said, without places that were cleared in the meantime.
    private func places(of element: Int, in s: Seen, _ feed: any TableFeed) -> [Place] {
        guard let size = s.views.first?.size else { return [] }
        let now = feed.frame.flatMap(Glance.init) ?? s.glance, changes = now.changes(since: s.glance)
        let found = Finder.merged(s.views.map { $0.found[element] ?? [] }, within: 0.01 * size.x)
            .map { Place(isSure: $0.certainty == .sure, outline: $0.outline.map { $0 / size }, middle: $0.middle / size, rivals: $0.rivals, wasSure: $0.certainty == .sure) }
            .filter { changes.share(within: $0.outline) < 0.4 }
        let answers = answers.filter { $0.element == element && now.changes(since: $0.glance).share(within: $0.place.outline) < 0.4 }
        return answers.filter(\.isThere).map(\.place) + found.filter { f in !answers.contains { simd_distance($0.place.middle, f.middle) < 0.012 } }
    }

    private func show(_ found: [Place], left: Int) {
        var new: [Light] = found.map { f in
            let same = lights.first { $0.state != .taken && simd_distance($0.middle, f.middle) < 0.02 }
            if same == nil { lastLight += 1 }
            return Light(id: same?.id ?? lastLight, isSure: f.isSure, outline: f.outline, middle: f.middle, rivals: f.rivals, wasSure: f.wasSure)
        }
        // Doubtful ones only distract while there are enough others.
        if new.count(where: \.isSure) >= max(1, left) { new.removeAll { !$0.isSure } }
        lights = new
    }

    /// Follows the live picture until there is a reason to look again; or, with `untilCalm`, until no hand is in the way of a photo that is
    /// still needed, which is when it returns true.
    private func watch(_ feed: any TableFeed, _ s: Seen, _ count: Int, untilCalm: Bool = false) async -> Bool {
        var before = s.glance, calm = 0, missed = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: Capture.glancePause)
            if let c = stand?.camera, let used = s.views.first?.look.scene.camera, c.isNotably(differentFrom: used) { return false }
            guard let now = feed.frame.flatMap(Glance.init) else {
                missed += 1
                if missed > 25 { close(); phase = .missing; sources.open(); begin(); return false }
                continue
            }
            missed = 0
            calm = now.changes(since: before).share() < 0.003 ? calm + 1 : 0
            before = now
            let changes = now.changes(since: s.glance), hasArm = changes.reachesIn && calm < 40
            for i in lights.indices where lights[i].state != .taken {
                let isGone = changes.share(within: lights[i].outline) > 0.4
                if isGone, calm >= 3, !hasArm {
                    lights[i].state = .taken
                    takenCount += 1
                    record(.taken, lights[i], s)
                } else {
                    let state: Light.State = isGone ? .covered : .lit
                    if lights[i].state != state { lights[i].state = state }
                }
            }
            if untilCalm, takenCount >= count { return false }
            guard calm >= (untilCalm ? 2 : 5), !hasArm, takenCount < count else { continue }
            // Something else may be in view now, or the lights are off by a little.
            if changes.share() > (lights.contains { $0.state == .lit } ? 0.06 : 0.004) { seen = nil; return false }
            if untilCalm { return true }
        }
        return false
    }

    // MARK: What the user says about it

    private struct Answer {
        let element: Int
        var place: Place
        /// Whether the piece is there, or something else.
        let isThere: Bool
        /// Only holds as long as the place looks like this.
        let glance: Glance
        /// The report it comes from.
        let number: Int
    }

    /// The light that somebody means who points at a place in the live picture.
    func light(at place: SIMD2<Float>) -> Light? {
        lights.filter { $0.state != .taken && $0.isAt(place, proportion: Float(proportion)) }.min { simd_distance($0.middle, place) < simd_distance($1.middle, place) }
    }

    /// The user double-clicked in the live picture: a light to say that it is right, or else the piece that was missed.
    func report(at place: SIMD2<Float>) {
        guard wanted != nil, let s = seen, phase == .done || phase == .looking || phase == .flashing else { return }
        if let light = light(at: place) { return confirm(light, s) }
        record(.missed, at: place, wasSure: nil, s)
        // Until its outline is known, and if it cannot be told, a circle has to do.
        let ring = (0..<24).map { place + 0.016 * SIMD2(cos(Float($0) * .pi / 12), sin(Float($0) * .pi / 12) * Float(proportion)) }
        let number = answer(.missed, isThere: true, ring, place, wasSure: nil, s)
        Task {
            guard let finder = await finder?.value, let v = s.views.first, let i = answers.firstIndex(where: { $0.number == number }) else { return }
            guard let f = await Self.find(answers[i].element, at: place * v.size, in: v.look, finder), f.score > Self.leastFit, let i = answers.firstIndex(where: { $0.number == number }) else { return }
            answers[i].place = Place(isSure: true, outline: f.outline.map { $0 / v.size }, middle: f.middle / v.size, rivals: [], wasSure: nil)
            showAnswers()
        }
    }

    private func confirm(_ light: Light, _ s: Seen) {
        // Once is enough.
        guard let wanted, !answers.contains(where: { $0.element == wanted.element.id && $0.isThere && $0.place.middle == light.middle }) else { return }
        record(.right, light, s)
        _ = answer(.right, isThere: true, light.outline, light.middle, wasSure: light.wasSure, s)
    }

    /// The user says that a light is on another piece.
    func reject(_ light: Light) {
        guard let wanted, let s = seen else { return }
        record(.wrong, light, s)
        answers.removeAll { $0.element == wanted.element.id && $0.place.middle == light.middle }
        _ = answer(.wrong, isThere: false, light.outline, light.middle, wasSure: light.wasSure, s)
    }

    /// Remembers what the user said, shows it, and offers to take it back.
    private func answer(_ kind: Report.Kind, isThere: Bool, _ outline: [SIMD2<Float>], _ middle: SIMD2<Float>, wasSure: Bool?, _ s: Seen) -> Int {
        guard let wanted else { return 0 }
        lastNote += 1
        answers.append(Answer(element: wanted.element.id, place: Place(isSure: true, outline: outline, middle: middle, rivals: [], wasSure: wasSure), isThere: isThere, glance: feed?.frame.flatMap(Glance.init) ?? s.glance, number: lastNote))
        show(Note(kind: kind, place: middle, number: lastNote))
        showAnswers()
        return lastNote
    }

    /// Below this the outline of a piece that was pointed out would only confuse.
    private static let leastFit: Float = -3

    /// The last report was a slip.
    func withdrawReport() {
        guard let note, let s = seen else { return }
        answers.removeAll { $0.number == note.number }
        record(.withdrawn, at: note.place, wasSure: nil, s)
        self.note = nil
        showAnswers()
    }

    /// The piece that was just picked up is not the right one after all.
    func rejectTaken() {
        guard let wanted, let s = seen, let i = lights.lastIndex(where: { $0.state == .taken }) else { return }
        record(.wrong, lights[i], s)
        lights.remove(at: i)
        takenCount -= 1
        // The rest of the table is still as it was, so what was found there counts.
        if takenCount < wanted.count { work?.cancel(); work = Task { await run() } }
    }

    private func showAnswers() {
        guard let wanted, let s = seen, let feed else { return }
        show(places(of: wanted.element.id, in: s, feed), left: wanted.count - takenCount)
    }

    private func show(_ new: Note) {
        note = new
        Task {
            try? await Task.sleep(for: .seconds(6))
            if note == new { note = nil }
        }
    }

    private func record(_ kind: Report.Kind, _ light: Light, _ s: Seen) { record(kind, at: light.middle, wasSure: light.wasSure, s) }

    private func record(_ kind: Report.Kind, at place: SIMD2<Float>, wasSure: Bool?, _ s: Seen) {
        guard let wanted, let size = s.views.first?.size else { return }
        let at = place * size, camera = s.views.first?.look.scene.camera
        let report = Report(kind: kind, element: wanted.element.number, name: wanted.element.name, step: wanted.step, x: Int(at.x), y: Int(at.y), wasSure: wasSure,
                            pictures: s.time.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))),
                            camera: camera.map { [$0.distance, $0.up.x, $0.up.y, $0.up.z] })
        let photos = Dictionary(s.views.map { ($0.isFlash ? "flash" : "live", $0.picture) }) { a, _ in a }
        Task.detached(priority: .utility) { await ReportBook.shared.add(report, photos: photos) }
    }

    // MARK: Away from the main thread

    @concurrent private static func finder(_ kit: [(Int, String, Int)]) async -> Finder? { ProjectFolder.library().map { Finder(kit: kit, library: $0) } }
    @concurrent private static func find(_ id: Int, in look: Look, _ finder: Finder) async -> [Finder.Find] { finder.find(id, in: look) }
    @concurrent private static func find(_ id: Int, at pixel: SIMD2<Float>, in look: Look, _ finder: Finder) async -> Finder.Find? { finder.find(id, at: pixel, in: look) }
    @concurrent private static func look(_ p: Photo, _ isFlash: Bool, _ camera: TableCamera) async -> Look { Look(p, isFlash: isFlash, camera: camera) }
    @concurrent private static func survey(_ p: Photo, _ isFlash: Bool, _ focal: Float, _ known: TableCamera?, _ finder: Finder) async -> TableCamera? { finder.survey(p, isFlash: isFlash, focal: focal, known: known) }

    @concurrent private static func photo(_ frame: CVPixelBuffer) async -> Photo? { Photo(frame) }

    /// The photo as the live camera would have taken it; nothing if the two do not fit.
    @concurrent private static func laidOver(_ still: Photo, _ frame: CVPixelBuffer, _ known: PhotoMapping?) async -> (picture: Photo, mapping: PhotoMapping)? {
        guard let live = Photo(frame), let mapping = PhotoMapping(photo: still, frame: live) ?? known else { return nil }
        return (still.warped(by: mapping, width: live.width, height: live.height), mapping)
    }
}

/// How a camera stands above the table, remembered between launches.
private struct Stand {
    let source: String
    private(set) var camera: TableCamera?
    /// Checked with the last photo.
    var isFresh = false

    init(source: String) {
        self.source = source
        if let v: [Double] = Settings.value("Stand \(source)"), v.count == 7 {
            let f = v.map(Float.init)
            camera = TableCamera(focal: f[0], center: SIMD2(f[1], f[2]), up: SIMD3(f[3], f[4], f[5]), distance: f[6])
        }
    }

    mutating func set(_ new: TableCamera) {
        // Every measurement is a little off, so what is known already counts as well.
        var c = new
        if let old = camera, old.center == new.center, !new.isNotably(differentFrom: old, by: 2) {
            c.distance = (old.distance * 0.6 + new.distance * 0.4)
            c.up = simd_normalize(old.up * 0.6 + new.up * 0.4)
        }
        camera = c
        isFresh = true
        Settings.set([c.focal, c.center.x, c.center.y, c.up.x, c.up.y, c.up.z, c.distance].map(Double.init), for: "Stand \(source)")
    }
}

extension TableCamera {
    /// Enough to put the search off.
    fileprivate nonisolated func isNotably(differentFrom other: TableCamera, by k: Float = 1) -> Bool {
        abs(distance / other.distance - 1) > 0.01 * k || simd_distance(up, other.up) > 0.015 * k
    }
}
