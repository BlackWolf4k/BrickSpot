/// Which places of a part are shown. These are the numbers to change to see more or fewer of them.
public enum Rules {
    /// Every place that is sure is shown, and a doubtful one if the picture matches the part at least so closely, from 0 to 1.
    public static let close: Float = 0.9
    /// If that leaves nothing at all, doubtful places that match better than this are shown.
    public static let fair: Float = 0.8

    /// From which chance on a place counts as sure: with flash, in room light, and in room light for colours that nobody has measured yet. Room
    /// light has to be clearer about it, because the flash can still settle doubts.
    static let sure: (flash: Float, room: Float, guessed: Float) = (0.75, 0.9, 0.98)
    /// A doubtful place also needs this chance to be the part. Otherwise something that looks much the same is more likely to lie there. Next to
    /// sure places it needs a better one, because then nobody has to rely on it.
    static let doubtful: (alone: Float, nextToSure: Float) = (0.2, 0.4)
}

extension [Place] {
    /// Those that are worth showing, as `Rules` say.
    public var worthShowing: [Place] {
        let least = contains(where: \.isSure) ? Rules.doubtful.nextToSure : Rules.doubtful.alone
        let good = filter { $0.isSure || $0.match >= Rules.close && $0.chance >= least }
        return good.isEmpty ? filter { $0.match > Rules.fair } : good
    }
}
