import ManualKit
import SwiftUI

/// What there is to say about the table: how the search for the piece that is lit up is going, or how much of the open page is found already.
struct TableCard: View {
    /// The piece, or all that it may be if the manual does not tell for sure.
    let targets: [PieceTarget]
    /// It was clicked, and stays. Otherwise the pointer just rests on it.
    let isPicked: Bool
    let isBeside: Bool
    let size: CGSize
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if targets.count > 1 { several } else if let target = targets.first { piece(target) } else { PageStatus(spotter: model.spotter, isReady: model.reader?.pointer != nil) }
        }
        .padding(.top, isBeside ? 2 : 12)
        .padding(.leading, isBeside ? 18 : 4)
        .padding(.trailing, isBeside ? 0 : 4)
    }

    @ViewBuilder private func piece(_ target: PieceTarget) -> some View {
        // How to report mistakes has to wait until there is room for it.
        let status = SearchStatus(spotter: model.spotter, needed: target.quantityInStep ?? 1, isPicked: isPicked, hasHint: isBeside || size.width > 440 || size.height > 150), rivals = rivals
        if isBeside {
            VStack(alignment: .leading, spacing: 14) {
                HighlightedPart(element: target.element, outline: target.outline, room: CGSize(width: 150, height: min(130, size.height * 0.28)), margin: 22)
                title(target)
                status
                if !rivals.isEmpty { Choice(title: "Looks just like:", elements: rivals) }
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                let tile = min(150, size.height - 24)
                HighlightedPart(element: target.element, outline: target.outline, room: CGSize(width: tile * 1.15 - 28, height: tile - 28), margin: 14)
                VStack(alignment: .leading, spacing: 5) {
                    title(target)
                    status
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !rivals.isEmpty { Choice(title: "Looks just like:", elements: rivals) }
            }
        }
    }

    /// Nobody knows yet which part the piece is.
    private var several: some View {
        let layout = isBeside ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return layout {
            VStack(alignment: .leading, spacing: 5) {
                Text("One of \(targets.count) pieces").font(size.height > 180 ? .title2.weight(.semibold) : .headline)
                Text("Click it to say which one it is.").foregroundStyle(.secondary)
                SearchStatus(spotter: model.spotter, needed: 1, isPicked: true, hasHint: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Choice(title: "It may be:", elements: targets.prefix(4).map(\.element))
        }
    }

    private func title(_ target: PieceTarget) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(target.element.name).font(size.height > 180 ? .title2.weight(.semibold) : .headline).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                need(target, total: " · \(target.element.quantity) in the box")
                need(target, total: "")
            }
        }
    }

    private func need(_ target: PieceTarget, total: String) -> some View {
        HStack(spacing: 10) {
            Text((target.step.flatMap { step in target.quantityInStep.map { "Step \(step) needs \($0)" } } ?? "Element \(target.element.number)") + total)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            // Parts boxes and the parts list leave no doubt.
            if isPicked, target.hit.identity != nil { Button("Not this piece?") { model.correctTarget() }.buttonStyle(.link) }
        }
        .lineLimit(1)
    }

    /// What the doubtful lights may be instead, if there are no others.
    private var rivals: [ManualIndex.Element] {
        let lit = model.spotter.lights.filter { $0.state != .taken }, elements = model.reader?.pointer?.index.elements ?? []
        guard model.spotter.phase == .done, !lit.isEmpty, !lit.contains(where: \.isSure) else { return [] }
        return lit.flatMap(\.place.rivals).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3).compactMap { id in elements.first { $0.id == id } }
    }
}

/// A few parts to compare.
private struct Choice: View {
    let title: String
    let elements: [ManualIndex.Element]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) { ForEach(elements) { e in PartImage(element: e).frame(width: 46, height: 36).padding(7).background(Theme.paper, in: .rect(cornerRadius: 11)).help(e.name) } }
        }
        .fixedSize()
    }
}

/// A line with a symbol, or with a spinner while something is going on.
private struct StatusLine: View {
    enum Kind { case busy, good(String), plain(String) }
    let kind: Kind, text: String

    init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }

    var body: some View {
        switch kind {
        case .busy:
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                ProgressView().controlSize(.small).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.secondary)
        case .good(let symbol): line(symbol).fontWeight(.semibold)
        case .plain(let symbol): line(symbol)
        }
    }

    private func line(_ symbol: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            if case .good = kind { Image(systemName: symbol).foregroundStyle(Theme.highlight) } else { Image(systemName: symbol).foregroundStyle(.secondary) }
        }
    }
}

/// Says in a sentence or two what the camera sees of the piece.
private struct SearchStatus: View {
    let spotter: Spotter
    let needed: Int
    /// Whether it stays lit when the pointer goes elsewhere, for example here.
    let isPicked: Bool
    let hasHint: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if spotter.camera.state == .live {
                let lit = spotter.lights.filter { $0.state != .taken }
                switch spotter.phase {
                case .flashing: StatusLine(.busy, lit.isEmpty ? "Taking a closer look with the flash…" : "Looking for more with the flash…")
                case .looking: StatusLine(.busy, lit.isEmpty ? "Looking for it…" : "Looking for more…")
                case .done: result(lit)
                default: TableProblem(phase: spotter.phase)
                }
            }
        }
        .animation(.snappy, value: spotter.phase)
        .animation(.snappy, value: spotter.lights)
    }

    /// "93 %", or "82 to 88 %"
    private static func percent(_ lit: [Spotter.Light]) -> String {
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

    /// What a click or two would do.
    private func hint(isLit: Bool) -> String {
        if !isPicked { return !isLit && spotter.canLookCloser ? "Click the piece, and the flash takes a closer look." : "Click the piece to keep it lit." }
        return isLit ? "Double-click a light if it is right, right-click it if it is wrong. Double-click any brick that was missed. Then save the table." : "Can you see it? Double-click it, and BrickSpot notes what it missed."
    }

    @ViewBuilder private func result(_ lit: [Spotter.Light]) -> some View {
        let sure = lit.count(where: \.isSure), left = needed - spotter.takenCount
        if !spotter.isKnown {
            StatusLine(.plain("cube.transparent"), "The part library doesn't have this shape, so it can't be lit up. Compare with the picture.")
        } else if left <= 0 {
            StatusLine(.good("checkmark.circle.fill"), needed == 1 ? "Got it!" : "Got all \(needed)!")
            if isPicked { Button("Wrong piece?") { spotter.rejectTaken() }.buttonStyle(.link).help("Notes that the light was wrong, and looks again") }
        } else if sure > 0 {
            StatusLine(.good("scope"), sure == 1 ? "Here it is!" : sure == 2 ? "Here are two!" : "\(sure) of them are lit up!")
            let more = lit.count - sure, note = Self.note(sure: sure, more: more, left: left)
            if !note.isEmpty { Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        } else if !lit.isEmpty {
            StatusLine(.plain("questionmark.circle"), lit.count == 1 ? "This could be it, with a match of \(Self.percent(lit)). Pick it up and compare." : "It could be one of these, with a match of \(Self.percent(lit)). Pick them up and compare.")
        } else {
            StatusLine(.plain("eye"), "Not in sight. It may be hidden under other pieces. Spread them a little, and the search starts again.")
        }
        if spotter.isKnown, spotter.isCalibrating || !isPicked, left > 0, hasHint {
            Text(hint(isLit: !lit.isEmpty))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// While no piece is lit up: how much of the open page is found already.
private struct PageStatus: View {
    let spotter: Spotter
    /// Whether the pieces of the manual are known.
    let isReady: Bool

    var body: some View {
        let progress = spotter.progress
        VStack(alignment: .leading, spacing: 6) {
            if !isReady {
                Text("The pieces light up here as soon as the manual is read.").font(.headline)
            } else {
                Text("Point at a piece in the manual, and it lights up here.").font(.headline)
                if spotter.camera.state == .live {
                    if [.done, .looking, .flashing].contains(spotter.phase) {
                        if progress.total > 0 {
                            if progress.isDone { StatusLine(progress.found > 0 ? .good("checkmark.circle") : .plain("eye"), Self.summary(progress)) }
                            else { StatusLine(.busy, "Looking for what this page needs: \(progress.found) of \(progress.total) found so far…") }
                        }
                    } else { TableProblem(phase: spotter.phase) }
                }
            }
        }
        .animation(.snappy, value: progress)
    }

    private static func summary(_ p: Spotter.Progress) -> String {
        if p.found == p.total { return p.total == 1 ? "The part this page needs is in sight." : "\(p.total == 2 ? "Both" : "All \(p.total)") parts this page needs are in sight." }
        return p.found == 0 ? "Nothing this page needs is in sight. It may be hidden under other pieces." : "\(p.found) of the \(p.total) parts this page needs \(p.found == 1 ? "is" : "are") in sight."
    }
}

/// What keeps the table from being searched, or delays it.
private struct TableProblem: View {
    let phase: Spotter.Phase

    var body: some View {
        switch phase {
        case .measuring: StatusLine(.busy, "Working out where the camera stands. This is only needed the first time.")
        case .dark: StatusLine(.plain("eye.slash"), "Too dark to see anything. Is the lens covered?")
        case .paused: StatusLine(.plain("pause.circle"), "The iPhone has paused its camera, so the picture stands still. Tap Resume on the iPhone, or lock it again.")
        case .empty: StatusLine(.plain("questionmark.square.dashed"), "No bricks in sight. Spread some on a white surface, with the camera about 30 cm above it and pointing straight down.")
        case .blind: StatusLine(.plain("shippingbox"), "The part library is missing. BrickSpot has to stay in the folder that also holds “Library”.")
        default: EmptyView()
        }
    }
}

/// A part as drawn in the manual, with the same glow it gets in the live picture.
private struct HighlightedPart: View {
    let element: ManualIndex.Element
    let outline: CGPath
    let room: CGSize
    let margin: CGFloat

    var body: some View {
        if let image = NSImage(data: element.picture), let pixels = image.representations.first {
            // The artwork is small; beyond this it only gets blurry.
            let w = CGFloat(pixels.pixelsWide), h = CGFloat(pixels.pixelsHigh), k = min(1.6, room.width / w, room.height / h)
            ManualImage(image: image)
                .frame(width: w * k, height: h * k)
                .overlay {
                    UnitOutline(path: outline).fill(Theme.highlight.opacity(0.18))
                    UnitOutline(path: outline).stroke(Theme.highlight.mix(with: .white, by: 0.35), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                        .shadow(color: Theme.highlight, radius: margin / 3)
                }
                .padding(margin)
                .background(Theme.paper, in: .rect(cornerRadius: margin * 0.9))
                .accessibilityElement()
                .accessibilityLabel(element.name)
        }
    }
}
