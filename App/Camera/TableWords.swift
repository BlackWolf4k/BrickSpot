import ManualKit
import PieceFinder

/// Something to say about the table, in a sentence or two. The card next to the live picture shows it, and so does a browser.
struct StatusWords: Equatable {
    enum Kind: String, Encodable { case busy, good, plain }

    let kind: Kind
    /// From SF Symbols; nothing while something is going on.
    var symbol = ""
    let text: String
    /// What to know besides.
    var note = ""
    #if !RELEASE
    /// The last piece that was needed has just been picked up.
    var isComplete = false
    #endif

    static func busy(_ text: String) -> StatusWords { StatusWords(kind: .busy, text: text) }
    static func good(_ symbol: String, _ text: String, note: String = "") -> StatusWords { StatusWords(kind: .good, symbol: symbol, text: text, note: note) }
    static func plain(_ symbol: String, _ text: String) -> StatusWords { StatusWords(kind: .plain, symbol: symbol, text: text) }
}

extension Spotter {
    /// How the search is going for the piece that is lit up, of which a step needs so many.
    func words(needed: Int) -> StatusWords? {
        guard camera.state == .live else { return nil }
        let lit = lights.filter(\.isThere)
        return switch phase {
        case .flashing: .busy(lit.isEmpty ? "Taking a closer look with the flash…" : "Looking for more with the flash…")
        case .looking: .busy(lit.isEmpty ? "Looking for it…" : "Looking for more…")
        case .done: result(lit, needed)
        default: problem
        }
    }

    private func result(_ lit: [Light], _ needed: Int) -> StatusWords {
        let sure = lit.count(where: \.isSure)
        if !isKnown { return .plain("cube.transparent", "The part library doesn't have this shape, so it can't be lit up. Compare with the picture.") }
        #if RELEASE
        // Nobody counts what is taken, so there is no telling how many are still needed after that.
        if isTouched, lit.isEmpty { return .plain("eye", "No more of them in sight.") }
        let left = isTouched ? sure : needed
        #else
        let left = needed - takenCount
        if left <= 0 {
            var words = StatusWords.good("checkmark.circle.fill", needed == 1 ? "Got it!" : "Got all \(needed)!")
            words.isComplete = true
            return words
        }
        #endif
        if sure > 0 { return .good("scope", sure == 1 ? "Here it is!" : sure == 2 ? "Here are two!" : "\(sure) of them are lit up!", note: Self.note(sure: sure, more: lit.count - sure, left: left)) }
        if !lit.isEmpty {
            return .plain("questionmark.circle", lit.count == 1 ? "This could be it, with a match of \(Self.percent(lit)). Pick it up and compare." : "It could be one of these, with a match of \(Self.percent(lit)). Pick them up and compare.")
        }
        return .plain("eye", "Not in sight. It may be hidden under other pieces. Spread them a little, and the search starts again.")
    }

    /// "93 %", or "82 to 88 %"
    private static func percent(_ lit: [Light]) -> String {
        // Never more than 99: nothing is certain here.
        let all = lit.map { min(99, Int(($0.place.match * 100).rounded(.down))) }, low = all.min() ?? 0, high = all.max() ?? 0
        return low == high ? "\(high) %" : "\(low) to \(high) %"
    }

    /// What there is to say about the number of lights: how many to take, and what the dashed ones mean.
    private static func note(sure: Int, more: Int, left: Int) -> String {
        if sure < left { return "You need \(left). " + (more == 0 ? "The rest may be hidden under other pieces." : more == 1 ? "The dashed one could be another." : "The dashed ones could be more of them.") }
        let take = sure > left ? "Take any \(left == 1 ? "one" : "\(left)"). " : ""
        return take + (more == 0 ? "" : more == 1 ? "The dashed one looks very similar." : "The dashed ones look very similar.")
    }

    /// What a click or two would do for the piece that is lit up; nothing if that is no use now.
    func hint(needed: Int, isPicked: Bool, _ wording: Wording) -> String? {
        guard camera.state == .live, phase == .done, isKnown else { return nil }
        #if !RELEASE
        if needed <= takenCount { return nil }
        #endif
        let isLit = lights.contains(where: \.isThere)
        if !isPicked { return !isLit && canLookCloser ? "\(wording.click) the piece, and the flash takes a closer look." : "\(wording.click) the piece to keep it lit." }
        #if os(macOS) && !RELEASE
        guard isCalibrating else { return nil }
        let twice = "Double-\(wording.click.lowercased())"
        return isLit ? "\(twice) a light if it is right, \(wording.menu) it if it is wrong. \(twice) any brick that was missed. Then save the table." : "Can you see it? \(twice) it, and BrickSpot notes what it missed."
        #else
        return nil
        #endif
    }

    /// What the doubtful lights may be instead, by their numbers in the manual, if there are no others.
    var rivals: [Int] {
        let lit = lights.filter(\.isThere)
        guard phase == .done, !lit.isEmpty, !lit.contains(where: \.isSure) else { return [] }
        return Array(lit.flatMap(\.place.rivals).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3))
    }

    /// While no piece is lit up: how much of the open page is found already.
    var pageWords: StatusWords? {
        guard camera.state == .live else { return nil }
        guard [.done, .looking, .flashing].contains(phase) else { return problem }
        let p = progress
        if p.total == 0 { return nil }
        if !p.isDone { return .busy("Looking for what this page needs: \(p.found) of \(p.total) found so far…") }
        if p.found == 0 { return .plain("eye", "Nothing this page needs is in sight. It may be hidden under other pieces.") }
        if p.found < p.total { return .good("checkmark.circle", "\(p.found) of the \(p.total) parts this page needs \(p.found == 1 ? "is" : "are") in sight.") }
        return .good("checkmark.circle", p.total == 1 ? "The part this page needs is in sight." : "\(p.total == 2 ? "Both" : "All \(p.total)") parts this page needs are in sight.")
    }

    /// What keeps the table from being searched, or delays it.
    private var problem: StatusWords? {
        switch phase {
        case .measuring: return .busy("Measuring how high the camera is…")
        case .dark: return .plain("eye.slash", "Too dark to see anything. Is the lens covered?")
        case .paused: return .plain("pause.circle", "The iPhone has paused its camera, so the picture stands still. Tap Resume on the iPhone, or lock it again.")
        case .empty: return .plain("questionmark.square.dashed", "No bricks in sight. Spread some on a white surface, with the camera about 30 cm above it and pointing straight down.")
        case .lost: return .plain("ruler", "BrickSpot can't tell yet how high the camera is. Spread the bricks a little, so that some of them lie on their own.")
        case .blind:
            #if os(macOS)
            return .plain("shippingbox", "The part library is missing. A fresh copy of BrickSpot brings it back.")
            #else
            return .plain("shippingbox", "The part library is missing. Installing BrickSpot again brings it back.")
            #endif
        case .looking, .flashing, .done: return nil
        }
    }

    /// Why there is no live picture, as long as the camera cannot be used.
    var cameraWords: StatusWords? {
        switch camera.state {
        case .choosing, .live: return nil
        case .waking: return .busy("Waking up the camera…")
        case .resting: return .plain("moon.zzz", "The camera is resting, because nothing has happened for a while.")
        case .missing:
            #if os(macOS)
            return .plain("iphone.slash", "\(camera.sources.rememberedName) isn't connected. Keep the iPhone nearby, with Wi-Fi and Bluetooth on. The picture appears by itself.")
            #else
            return .plain("video.slash", "There is no picture from \(camera.sources.rememberedName). Another app may be using the camera, or its cable may be loose.")
            #endif
        case .refused:
            #if os(macOS)
            return .plain("lock", "macOS keeps the camera from BrickSpot. You can allow it in System Settings, under Privacy & Security.")
            #else
            return .plain("lock", "The iPad keeps the camera from BrickSpot. You can allow it in Settings.")
            #endif
        }
    }
}

extension PieceTarget {
    /// "Step 72 needs 2", or its number where it is just listed.
    var need: String { step.flatMap { step in quantityInStep.map { "Step \(step) needs \($0)" } } ?? "Element \(element.number)" }
    /// "8 in the box"
    var total: String { "\(element.quantity) in the box" }
}

extension Reader {
    /// What of the open page cannot be used yet, while the rest of the manual is still being read.
    var readingWords: StatusWords? {
        guard pointer != nil else { return .busy("Reading the parts lists of the manual…") }
        return unread.contains(page) ? .plain("book.pages", "The drawings on this page are still being read. The parts boxes work already.") : nil
    }

    /// What to call a piece, and what to say besides.
    func tag(for hit: PiecePointer.Hit, _ wording: Wording) -> (title: String, detail: String) {
        element(of: hit).map { ($0.name, $0.number) } ?? ("One of \(hit.candidates.count) pieces", "\(wording.click) to choose")
    }
}
