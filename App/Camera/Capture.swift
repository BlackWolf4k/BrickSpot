/// How the live camera works. With a better phone these are the numbers to raise: everything else adapts to the picture it gets. The user can
/// change them in the settings window.
nonisolated struct Capture: Equatable, Sendable {
    /// The largest live picture up to this size is used. An iPhone 14 gives a Mac 1920 × 1440 at most; that is as wide as 1080p, but shows a
    /// third more of the table.
    var size = PictureSize(width: 1920, height: 1440)
    /// The picture only has to look smooth, because single frames are searched, and only when something changed.
    var framesPerSecond = 24.0

    /// The camera rests when no piece was picked, no page turned and nothing moved on the table for so long; sooner if the window is out of sight.
    static let restsAfter = Duration.seconds(600), restsUnseenAfter = Duration.seconds(180)
}

/// In pixels.
nonisolated struct PictureSize: Hashable, Sendable {
    let width: Int, height: Int
}

/// When the live picture is looked at. That is counted in frames, so a faster camera also gets faster answers.
nonisolated struct Rhythm: Equatable, Sendable {
    /// How many frames a second the camera really takes.
    let framesPerSecond: Double

    /// From one glance at the live picture to the next, which notices when something on the table changes.
    static let glance = 4
    /// After a change the table has to be still for so many frames before a new picture goes to the search, so there is never more than one in
    /// that time.
    static let search = 20
    /// The light on the table is measured 2.5 times as often, so that the colours are right by the time a picture is searched.
    static let light = search * 2 / 5

    func time(of frames: Int) -> Duration { .seconds(Double(frames) / framesPerSecond) }
    /// How many glances fit into a time.
    func glances(in time: Duration) -> Int { Int((time / self.time(of: Self.glance)).rounded(.up)) }
}
