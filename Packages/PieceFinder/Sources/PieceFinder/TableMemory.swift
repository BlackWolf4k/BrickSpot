import simd

/// A place where a part lies or may lie. All positions are shares of the picture, so they hold for the live picture as well as for photos.
public struct Place: Sendable, Equatable {
    public let isSure: Bool
    public let outline: [SIMD2<Float>], middle: SIMD2<Float>
    /// How closely the picture matches the part, and the chance that it is not another one that looks much the same, both from 0 to 1.
    public let match: Float, chance: Float
    /// Other parts that may just as well be what lies there, best first.
    public let rivals: [Int]
    /// Whether the search was sure of it; nothing if it missed the piece and somebody pointed it out.
    public let wasSure: Bool?

    public init(isSure: Bool, outline: [SIMD2<Float>], middle: SIMD2<Float>, match: Float = 1, chance: Float = 1, rivals: [Int] = [], wasSure: Bool?) {
        self.isSure = isSure; self.outline = outline; self.middle = middle; self.match = match; self.chance = chance; self.rivals = rivals; self.wasSure = wasSure
    }

    /// `size` is that of the picture it was found in.
    public init(_ f: Finder.Find, in size: SIMD2<Float>) {
        self.init(isSure: f.certainty == .sure, outline: f.outline.map { $0 / size }, middle: f.middle / size, match: f.match, chance: f.chance, rivals: f.rivals, wasSure: f.certainty == .sure)
    }

    /// The same place, after a closer look has cast doubt on it.
    var doubted: Place { Place(isSure: false, outline: outline, middle: middle, match: match, chance: chance, rivals: rivals, wasSure: wasSure) }

    /// Whether both mean the same piece.
    func isSame(as other: Place) -> Bool { simd_distance(middle, other.middle) < 0.012 }
}

/// What is known about where the parts lie on a table: from all the times it was searched, and from what somebody said about it. Everything
/// counts for as long as nothing changes at its place, so only what was touched has to be searched for again.
public struct TableMemory: Sendable {
    private struct Known: Sendable { var place: Place; let moment: Int, isFlash: Bool }
    private struct Search: Hashable { let part: Int, isFlash: Bool }
    private struct Answer: Sendable {
        let number: Int, part: Int, isThere: Bool, moment: Int
        /// Where somebody pointed.
        let point: SIMD2<Float>
        var place: Place, isExact: Bool
    }

    /// What the table looked like whenever something was learnt.
    private var moments: [Int: Glance] = [:]
    private var known: [Int: [Known]] = [:]
    /// When each part was last searched for, in room light and with the flash.
    private var searched: [Search: Int] = [:]
    private var answers: [Answer] = []
    /// Number of the moment that is being searched, and of the last photo with flash; 0 stands for none.
    private var current = 0, flashed = 0
    private var lastMoment = 0, lastAnswer = 0

    public init() {}

    // MARK: What was found

    /// A search that is worth doing in a picture of the table as it is now.
    public struct Errand: Sendable {
        public let part: Int, isFlash: Bool
        /// Where something has changed since the last search like it, as cells of a `Glance`; nil if it has to go through the whole picture.
        public let cells: [Bool]?
        let moment: Int
    }

    /// Remembers what the table looks like now, and drops what no longer lies where it did.
    public mutating func begin(_ glance: Glance) {
        var seen = Changes(now: glance, moments)
        known = known.mapValues { $0.filter { seen.isUntouched($0.place, since: $0.moment) } }
        current = add(glance)
    }

    /// The table was photographed with flash as it is now. That photo is good for as long as nothing changes, and after that for the rest of it.
    public mutating func flash() { flashed = current }

    /// What there is to search for a part, in the picture that was taken now or in the last photo with flash; nothing if that has been done. The
    /// search of a photo with flash takes in what room light showed then, so in room light only what has changed since is left to be done. But
    /// now and then room light clearly shows a piece that the flash does not: a `thorough` search in room light goes through all of it once.
    public func errand(for part: Int, isFlash: Bool, thorough: Bool = false) -> Errand? {
        let moment = isFlash ? flashed : current
        guard let now = moments[moment] else { return nil }
        let last = [isFlash || !thorough ? searched[Search(part: part, isFlash: true)] : nil, isFlash ? nil : searched[Search(part: part, isFlash: false)]].compactMap(\.self).max()
        guard let last, let then = moments[last] else { return Errand(part: part, isFlash: isFlash, cells: nil, moment: moment) }
        let cells = now.changes(since: then)
        return last < moment && cells.contains(true) ? Errand(part: part, isFlash: isFlash, cells: cells, moment: moment) : nil
    }

    /// Whether the pictures still are those in which this was to be searched for.
    public func isCurrent(_ e: Errand) -> Bool { e.moment == (e.isFlash ? flashed : current) && moments[e.moment] != nil }

    /// Adds what a search has found. A photo with flash shows more than room light: doubtful places only hold until it has been searched, and
    /// what only room light is sure of is doubtful then. Otherwise sure places stay known even if a later search misses them.
    public mutating func learn(_ finds: [Place], from errand: Errand) {
        let part = errand.part
        guard let then = moments[errand.moment] else { return }
        let old = known[part] ?? []
        func isUnseen(_ k: Known, by others: [Known]) -> Bool { !k.isFlash && !others.contains { $0.isFlash && $0.place.isSame(as: k.place) } }
        // Something may have changed there since the picture was taken.
        var seen = Changes(now: moments[current] ?? then, moments)
        var new = finds.filter { seen.isUntouched($0, since: errand.moment) }.map { Known(place: $0, moment: errand.moment, isFlash: errand.isFlash) }
        /// Whether this search has nothing to say about a place: it did not look there, or something has changed there after the picture.
        func isOld(_ k: Known) -> Bool {
            errand.cells?.share(within: k.place.outline) == 0 || k.moment > errand.moment && moments[k.moment].map { $0.changes(since: then).isOther(within: k.place.outline) } ?? false
        }
        /// Sure in room light, but not seen by the flash.
        var denied: [Known] = []
        if errand.isFlash {
            denied = (new + old).filter { $0.place.isSure && !isOld($0) && isUnseen($0, by: new) }
        } else if let photo = searched[Search(part: part, isFlash: true)].flatMap({ moments[$0] }) {
            // Where something has changed since the photo, it has no say.
            let cells = then.changes(since: photo), settled = new.filter { cells.share(within: $0.place.outline) == 0 && (!$0.place.isSure || isUnseen($0, by: old)) }
            denied = settled.filter(\.place.isSure)
            new.removeAll { k in settled.contains { $0.place == k.place } }
        }
        let sure = (new + old).filter { k in k.place.isSure && !denied.contains { $0.place == k.place } }
        let doubts = (new + old.filter { !errand.isFlash || isOld($0) }).filter { !$0.place.isSure } + denied.map { Known(place: $0.place.doubted, moment: $0.moment, isFlash: false) }
        var out: [Known] = []
        for k in sure + doubts where !out.contains(where: { $0.place.isSame(as: k.place) }) { out.append(k) }
        known[part] = out
        let search = Search(part: part, isFlash: errand.isFlash)
        searched[search] = max(searched[search] ?? 0, errand.moment)
    }

    /// Where a part lies as far as is known, what somebody said about it first.
    public func places(of part: Int, now: Glance) -> [Place] {
        var seen = Changes(now: now, moments)
        return places(of: part, &seen)
    }

    /// For how many of the given parts at least one place is sure.
    public func count(of parts: [Int], now: Glance) -> Int {
        var seen = Changes(now: now, moments)
        return parts.count { places(of: $0, &seen).contains(where: \.isSure) }
    }

    /// Everything that was found is out of date, for example because the camera was moved; and whatever a search still finds in older pictures.
    public mutating func forget() {
        known = [:]
        searched = [:]
        flashed = 0
        moments = moments.filter { m in answers.contains { $0.moment == m.key } }
    }

    /// The table looks different in another light, though nothing on it has moved: what is known stays known, but every search is worth doing again.
    public mutating func searchAgain(isFlash: Bool) { searched = searched.filter { $0.key.isFlash != isFlash } }

    // MARK: What somebody said

    /// Notes that a part is at a place, or is not; returns a number to refer to it.
    public mutating func tell(_ place: Place, of part: Int, isThere: Bool, now: Glance) -> Int {
        answers.removeAll { $0.part == part && $0.place.isSame(as: place) }
        lastAnswer += 1
        // The search has found the outline of a light. That of a piece it has missed still has to be found.
        answers.append(Answer(number: lastAnswer, part: part, isThere: isThere, moment: add(now), point: place.middle, place: place, isExact: place.wasSure != nil))
        return lastAnswer
    }

    /// Where exactly the piece lies that was pointed out.
    public mutating func correct(_ answer: Int, to place: Place) {
        guard let i = answers.firstIndex(where: { $0.number == answer }) else { return }
        answers[i].place = place
        answers[i].isExact = true
    }

    public mutating func takeBack(_ answer: Int) { answers.removeAll { $0.number == answer } }

    /// Whether somebody has said that the part is there.
    public func isConfirmed(_ place: Place, of part: Int) -> Bool { answers.contains { $0.part == part && $0.isThere && $0.place.isSame(as: place) } }

    /// How much has been said that still holds, because nothing has changed at its place.
    public func answerCount(now: Glance) -> Int {
        var seen = Changes(now: now, moments)
        return answers.count { seen.isUntouched($0.place, since: $0.moment) }
    }

    #if !RELEASE
    /// Everything that has been said about the table and still holds, for each part, together with the lights that nobody has said anything about.
    /// Those of `parts` are included in any case. `size` is that of the pictures.
    public func marks(with parts: [Int], now: Glance, in size: SIMD2<Float>) -> [(part: Int, marks: [CheckedTable.Mark])] {
        var seen = Changes(now: now, moments)
        let valid = answers.filter { seen.isUntouched($0.place, since: $0.moment) }
        return Set(valid.map(\.part) + parts).sorted().compactMap { part in
            let said = valid.filter { $0.part == part }
            let left = places(of: part, &seen).worthShowing.filter { p in !said.contains { $0.place.isSame(as: p) } }
            let marks = said.map { a in
                CheckedTable.Mark(!a.isThere ? .wrong : a.place.wasSure == nil ? .missed : .right, at: a.point, outline: a.isExact ? a.place.outline : [], wasSure: a.place.wasSure, in: size)
            } + left.map { CheckedTable.Mark(.lit, at: $0.middle, outline: $0.outline, wasSure: $0.wasSure, in: size) }
            return marks.isEmpty ? nil : (part, marks)
        }
    }
    #endif

    // MARK: Details

    private mutating func add(_ glance: Glance) -> Int {
        let used = Set(known.values.joined().map(\.moment) + searched.values + answers.map(\.moment) + [current, flashed])
        moments = moments.filter { used.contains($0.key) }
        lastMoment += 1
        moments[lastMoment] = glance
        return lastMoment
    }

    private func places(of part: Int, _ seen: inout Changes) -> [Place] {
        let told = answers.filter { $0.part == part && seen.isUntouched($0.place, since: $0.moment) }
        let found = (known[part] ?? []).filter { seen.isUntouched($0.place, since: $0.moment) }.map(\.place)
        return told.filter(\.isThere).map(\.place) + found.filter { f in !told.contains { $0.place.isSame(as: f) } }
    }

    /// Compares the table with earlier moments, once for each.
    private struct Changes {
        let now: Glance, moments: [Int: Glance]
        private var known: [Int: [Bool]] = [:]

        init(now: Glance, _ moments: [Int: Glance]) { self.now = now; self.moments = moments }

        mutating func isUntouched(_ place: Place, since moment: Int) -> Bool {
            guard let then = moments[moment] else { return false }
            let changes = known[moment] ?? now.changes(since: then)
            known[moment] = changes
            return !changes.isOther(within: place.outline)
        }
    }
}
