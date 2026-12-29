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
            if targets.count > 1 { several } else if let target = targets.first { piece(target) } else { PageStatus(spotter: model.spotter, reader: model.reader) }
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
                Text("\(Wording.here.click) it to say which one it is.").foregroundStyle(.secondary)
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
                need(target, target.need + " · " + target.total)
                need(target, target.need)
            }
        }
    }

    private func need(_ target: PieceTarget, _ text: String) -> some View {
        HStack(spacing: 10) {
            Text(text).foregroundStyle(.secondary).monospacedDigit()
            // Parts boxes and the parts list leave no doubt.
            if isPicked, target.hit.identity != nil { Button("Not this piece?") { model.correctTarget() }.linkButton() }
        }
        .lineLimit(1)
    }

    /// What the doubtful lights may be instead, if there are no others.
    private var rivals: [ManualIndex.Element] {
        let elements = model.reader?.pointer?.index.elements ?? []
        return model.spotter.rivals.compactMap { id in elements.first { $0.id == id } }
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
    let words: StatusWords

    var body: some View {
        switch words.kind {
        case .busy:
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                ProgressView().controlSize(.small).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(words.text).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.secondary)
        case .good: line.fontWeight(.semibold)
        case .plain: line
        }
    }

    private var line: some View {
        Label { Text(words.text).fixedSize(horizontal: false, vertical: true) } icon: {
            if words.kind == .good { Image(systemName: words.symbol).foregroundStyle(Theme.highlight) } else { Image(systemName: words.symbol).foregroundStyle(.secondary) }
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
            if let words = spotter.words(needed: needed) {
                StatusLine(words: words)
                #if !RELEASE
                if words.isComplete, isPicked { Button("Wrong piece?") { spotter.rejectTaken() }.linkButton().help("Takes it back, and looks again") }
                #endif
                if !words.note.isEmpty { Text(words.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if hasHint, let hint = spotter.hint(needed: needed, isPicked: isPicked, .here) {
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(.snappy, value: spotter.phase)
        .animation(.snappy, value: spotter.lights)
    }
}

/// While no piece is lit up: how much of the open page is found already.
private struct PageStatus: View {
    let spotter: Spotter
    let reader: Reader?

    var body: some View {
        // Whether the pieces of the manual are known
        let isReady = reader?.pointer != nil
        VStack(alignment: .leading, spacing: 6) {
            Text(Wording.here.invitation(isReady: isReady)).font(.headline)
            if isReady, let words = spotter.pageWords { StatusLine(words: words) }
            #if RELEASE
            if let words = reader?.readingWords { StatusLine(words: words).foregroundStyle(.secondary) }
            #endif
        }
        .animation(.snappy, value: spotter.progress)
    }
}

/// A part as drawn in the manual, with the same glow it gets in the live picture.
private struct HighlightedPart: View {
    let element: ManualIndex.Element
    let outline: CGPath
    let room: CGSize
    let margin: CGFloat

    var body: some View {
        if let image = element.image {
            // The artwork is small; beyond this it only gets blurry.
            let w = CGFloat(image.width), h = CGFloat(image.height), k = min(1.6, room.width / w, room.height / h)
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
