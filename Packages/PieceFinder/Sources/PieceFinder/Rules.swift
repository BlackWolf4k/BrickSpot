/// Which places of a part are shown. These are the numbers to change to see more or fewer of them.
public enum Rules {
    /// Every place that is sure is shown, and a doubtful one if the picture matches the part at least so closely, from 0 to 1.
    public static let close: Float = 0.9
    /// If that leaves nothing at all, doubtful places that match better than this are shown.
    public static let fair: Float = 0.8

    /// From which chance on a place counts as sure: with flash, in room light, and in room light for colours that nobody has measured yet. Room
    /// light has to be clearer about it, because the flash can still settle doubts.
    static let sure: (flash: Float, room: Float, guessed: Float) = (0.75, 0.9, 0.98)
    /// Below this chance something else lies there, however much it looks like the part.
    static let doubtful: Float = 0.2
}

extension [Place] {
    /// Those that are worth showing, as `Rules` say.
    public var worthShowing: [Place] {
        let good = filter { $0.isSure || $0.match >= Rules.close }
        return good.isEmpty ? filter { $0.match > Rules.fair } : good
    }
}
