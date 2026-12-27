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
        var state = State.lit
    }

    let sources = CameraSources()
    private(set) var phase = Phase.waking
    private(set) var lights: [Light] = []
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

    @ObservationIgnored private var wanted: (element: Int, count: Int)?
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

    func look(for element: ManualIndex.Element, count: Int) {
        wanted = (element.id, count)
        insistsOnFlash = false
        begin()
    }

    /// The manual is in front again. The camera stays ready for the next piece for a while.
    func rest() {
        work?.cancel()
        wanted = nil
        lights = []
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
        let glance: Glance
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
        isKnown = finder.parts.first { $0.id == wanted.element }?.isKnown ?? false
        guard isKnown else { phase = .done; return }
        while !Task.isCancelled {
            if phase != .dark, phase != .empty { phase = .looking }
            guard var s = await see(feed, finder) else { try? await Task.sleep(for: .milliseconds(500)); continue }
            let left = wanted.count - takenCount
            var found = places(of: wanted.element, in: s, feed)
            for i in s.views.indices where s.views[i].found[wanted.element] == nil && found.count(where: { $0.certainty == .sure }) < left {
                s.views[i].found[wanted.element] = await Self.find(wanted.element, in: s.views[i].look, finder)
                found = places(of: wanted.element, in: s, feed)
            }
            guard !Task.isCancelled else { return }
            seen = s
            show(found, s, left: left)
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

    /// Where a piece lies according to what was found so far, without places that were cleared in the meantime.
    private func places(of element: Int, in s: Seen, _ feed: any TableFeed) -> [Finder.Find] {
        guard let size = s.views.first?.size else { return [] }
        let changes = (feed.frame.flatMap(Glance.init) ?? s.glance).changes(since: s.glance)
        return Finder.merged(s.views.map { $0.found[element] ?? [] }, within: 0.01 * size.x).filter { changes.share(within: $0.outline.map { $0 / size }) < 0.4 }
    }

    private func show(_ found: [Finder.Find], _ s: Seen, left: Int) {
        guard let size = s.views.first?.size else { lights = []; return }
        var new: [Light] = found.map { f in
            let outline = f.outline.map { $0 / size }, middle = f.middle / size
            let same = lights.first { $0.state != .taken && simd_distance($0.middle, middle) < 0.02 }
            if same == nil { lastLight += 1 }
            return Light(id: same?.id ?? lastLight, isSure: f.certainty == .sure, outline: outline, middle: middle, rivals: f.rivals)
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
                if isGone, calm >= 3, !hasArm { lights[i].state = .taken; takenCount += 1 } else {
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

    // MARK: Away from the main thread

    @concurrent private static func finder(_ kit: [(Int, String, Int)]) async -> Finder? { ProjectFolder.library().map { Finder(kit: kit, library: $0) } }
    @concurrent private static func find(_ id: Int, in look: Look, _ finder: Finder) async -> [Finder.Find] { finder.find(id, in: look) }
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
