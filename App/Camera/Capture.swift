/// How the live camera works. With a better phone these are the numbers to raise: everything else adapts to the picture it gets.
nonisolated enum Capture {
    /// The largest live picture up to this size is used. An iPhone 14 gives a Mac 1920 × 1440 at most; that is as wide as 1080p, but shows a
    /// third more of the table.
    static let width = 1920, height = 1440
    /// The picture only has to look smooth, because single frames are searched, and only when something changed.
    static let framesPerSecond = 24.0
    /// Pauses between two glances at the live picture that notice when a piece is taken.
    static let glancePause = Duration.milliseconds(160)
}
