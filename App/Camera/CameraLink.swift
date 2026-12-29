import AVFoundation
import PieceFinder
import SwiftUI

/// The way to the camera that looks at the table: which one it is, whether it works, and how it stands and is turned.
@Observable
final class CameraLink {
    enum State: Equatable {
        /// Nobody has said yet which camera to use.
        case choosing
        /// The chosen camera is not connected, or macOS keeps it from the app.
        case missing, refused
        case waking, live
        /// Switched off, because nothing has happened for a long time.
        case resting
    }

    let sources = CameraSources()
    private(set) var state = State.waking
    private(set) var feed: (any TableFeed)?
    /// Width of the live picture for a height of 1.
    private(set) var proportion: CGFloat = 4 / 3
    /// Quarter turns to the right, with which the live picture is shown.
    var turns: Int { (chosenTurns + (sources.chosen?.kind == .iPad ? hold : 0)) % 4 }
    /// Those that the user has chosen, for whoever sits on another side of the table than the camera thinks.
    private var chosenTurns = 0
    /// Those that the picture of an iPad's own camera needs because of the way the iPad is held.
    var hold = 0
    /// How it stands above the table.
    @ObservationIgnored var stand: Stand?
    /// What the user wants of the live picture; it counts from the next time the camera is switched on.
    var capture = Capture(Settings.value(captureKey) ?? []) { didSet { Settings.set(capture.numbers, for: Self.captureKey) } }
    private static let captureKey = "Capture"
    /// Id of the source that `feed` belongs to.
    @ObservationIgnored private var opened: String?
    @ObservationIgnored private var isAwake = false

    /// The camera that the user has chosen, if it is there.
    var device: AVCaptureDevice? { sources.chosen.flatMap(sources.device) }

    /// When to look at the live picture.
    var rhythm: Rhythm { Rhythm(framesPerSecond: feed?.framesPerSecond ?? capture.framesPerSecond) }

    /// What the live picture shows right now, in short.
    var glance: Glance? { feed?.frame.flatMap(Glance.init) }

    /// The camera that is open has been unplugged or has walked away.
    var isGone: Bool { opened.map { id in !sources.all.contains { $0.id == id } } ?? false }

    #if RELEASE
    /// Settles whether the app may use cameras, and starts looking for them, so that one is there by the time a manual is open.
    func prepare() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        sources.open()
    }
    #endif

    /// Makes sure that the chosen camera is running; otherwise `state` says what is in the way.
    func connect() async -> (any TableFeed)? {
        guard !Task.isCancelled else { return nil }
        sources.open()
        #if RELEASE
        for _ in 0..<30 where !sources.isDecided && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return nil }
        #endif
        guard sources.isDecided else { state = .choosing; return nil }
        if feed == nil { state = .waking }
        // An iPhone only shows up a moment after the first look for cameras.
        for _ in 0..<30 where sources.chosen == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return nil }
        guard let source = sources.chosen else { state = .missing; return nil }
        if opened != source.id || feed == nil {
            close()
            if source.id == CameraSource.samples.id { feed = SampleFeed() } else {
                guard await AVCaptureDevice.requestAccess(for: .video) else { state = .refused; return nil }
                guard !Task.isCancelled else { return nil }
                feed = sources.device(for: source).flatMap { try? LiveCamera(device: $0, capture: capture) }
            }
            opened = source.id
            chosenTurns = Settings.value("Turns \(source.id)") ?? 0
            stand = nil
            sampleNumber = 0
        }
        guard let feed else { state = .missing; return nil }
        if !isAwake {
            // The picture has to be on screen before the camera starts, or it stays black.
            for _ in 0..<40 where feed.layer.superlayer == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(25)) }
            guard !Task.isCancelled else { return nil }
            await feed.start()
            // It may have been closed in the meantime, and nobody else would switch it off again.
            guard self.feed === feed else { feed.stop(); return nil }
            isAwake = true
        }
        for _ in 0..<150 where feed.frame == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return nil }
        guard let frame = feed.frame else { close(for: .missing); return nil }
        let size = PictureSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        proportion = CGFloat(size.width) / CGFloat(size.height)
        if stand == nil, let opened { stand = Stand(source: opened, size: size) }
        state = .live
        return feed
    }

    func close(for reason: State = .waking) {
        feed?.stop()
        feed = nil
        opened = nil
        isAwake = false
        stand = nil
        state = reason
    }

    /// Waits until nothing moves in the live picture, but not forever.
    func calm() async -> Glance? {
        // Compared with the first glance since it was still, so that nothing that changes slowly goes unnoticed.
        var first = glance, last = first, still = 0
        let end = ContinuousClock.now + .seconds(3.3)
        while still < 3, .now < end {
            try? await Task.sleep(for: rhythm.time(of: 2))
            guard !Task.isCancelled else { return nil }
            guard let now = glance else { continue }
            if let first, now.changes(since: first).share() < 0.003, abs(now.brightness - first.brightness) < 0.01 { still += 1 } else { still = 0; first = now }
            last = now
        }
        return last
    }

    /// An iPhone that has paused its camera keeps sending the last picture, blurred. At work, no camera ever takes the same picture twice.
    func isPaused(_ picture: Photo) async -> Bool {
        guard await Self.isBlurred(picture), let before = glance else { return false }
        try? await Task.sleep(for: .milliseconds(300))
        return glance == before
    }

    @concurrent private static func isBlurred(_ p: Photo) async -> Bool { p.isBlurred }

    func turnPicture() {
        chosenTurns = (chosenTurns + 1) % 4
        if let id = opened { Settings.set(chosenTurns, for: "Turns \(id)") }
    }

    // MARK: Recorded samples

    /// Which one is showing, and how many there are.
    var sample: (number: Int, count: Int)? { (feed as? SampleFeed).map { (sampleNumber + 1, $0.names.count) } }
    private var sampleNumber = 0

    /// Turns to another one, when those are looked through.
    func showSample(_ step: Int) {
        guard let samples = feed as? SampleFeed else { return }
        samples.show(samples.position + step)
        sampleNumber = samples.position
    }
}

extension Capture {
    /// As it is remembered between launches.
    fileprivate init(_ numbers: [Double]) {
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 1 }) else { return }
        size = PictureSize(width: Int(numbers[0]), height: Int(numbers[1]))
        framesPerSecond = numbers[2]
    }

    fileprivate var numbers: [Double] { [Double(size.width), Double(size.height), framesPerSecond] }
}
