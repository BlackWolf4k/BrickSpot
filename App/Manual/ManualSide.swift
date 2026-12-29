import ManualKit
import SwiftUI

/// The left side of the window: one page of the manual. Everything else only shows up when the pointer asks for it. Fingers do not hover, so the
/// page slider is always there on an iPad.
struct ManualSide: View {
    let reader: Reader
    @Environment(AppModel.self) private var model

    var body: some View {
        PageView(reader: reader, picked: model.target?.hit) { model.look(for: $0) } point: { model.point(at: $0) }
            .overlay { GeometryReader { room in if let hover = reader.hover { PieceTag(hover: hover, room: room.size) } } }
            .overlay(alignment: .leading) { TurnHint(symbol: "chevron.left", isVisible: reader.turningSide == .left) }
            .overlay(alignment: .trailing) { TurnHint(symbol: "chevron.right", isVisible: reader.turningSide == .right) }
            .overlay(alignment: .bottom) { PageSlider(reader: reader) }
            .animation(.easeOut(duration: 0.12), value: reader.hover)
    }
}

/// Name of the piece under the pointer.
private struct PieceTag: View {
    let hover: Reader.Hover
    let room: CGSize

    var body: some View {
        let isAbove = hover.rect.minY > 54
        VStack(spacing: 1) {
            Text(hover.title).fontWeight(.semibold)
            Text(hover.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .glass(in: .capsule)
        .fixedSize()
        // A frame without size lets the tag grow away from the piece, whatever its length.
        .frame(width: 0, height: 0, alignment: isAbove ? .bottom : .top)
        .position(x: min(max(hover.rect.midX, 120), room.width - 120), y: isAbove ? hover.rect.minY - 10 : min(hover.rect.maxY + 10, room.height - 50))
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

private struct TurnHint: View {
    let symbol: String
    let isVisible: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.title2.weight(.semibold))
            .frame(width: 40, height: 40)
            .glass(in: .circle)
            .padding(12)
            .opacity(isVisible ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: isVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Leafs through the manual; appears at the bottom edge.
struct PageSlider: View {
    let reader: Reader
    /// How much room it takes where it is always there.
    static let height: CGFloat = 76
    @State private var isSliding = false
    @State private var isOver = false

    var body: some View {
        #if os(macOS)
        let isVisible = reader.isNearBottom || isSliding || isOver
        #else
        let isVisible = true
        #endif
        HStack(spacing: 14) {
            #if os(iOS)
            button("Previous Page", "chevron.left", by: -1)
            #endif
            Text(reader.title(ofPage: reader.page))
                .fontWeight(.semibold)
                .frame(width: 110, alignment: .leading)
            Slider(value: Binding { Double(reader.page) } set: { reader.show(page: Int($0.rounded())) }, in: 1...Double(max(2, reader.pages.pageCount))) { isSliding = $0 }
                .controlSize(.small)
                .accessibilityLabel("Page")
            Text("\(reader.page) of \(reader.pages.pageCount)")
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
            #if os(iOS)
            button("Next Page", "chevron.right", by: 1)
            #endif
        }
        .monospacedDigit()
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .glass(in: .capsule)
        .padding(14)
        .onHover { isOver = $0 }
        .opacity(isVisible ? 1 : 0)
        .offset(y: isVisible ? 0 : 8)
        .animation(.easeOut(duration: 0.18), value: isVisible)
        .allowsHitTesting(isVisible)
    }

    #if os(iOS)
    private func button(_ name: String, _ symbol: String, by n: Int) -> some View {
        Button { reader.turn(by: n) } label: { Image(systemName: symbol).fontWeight(.semibold).frame(width: 24, height: 24).roomForFingers() }
            .accessibilityLabel(name)
            .disabled(reader.page + n < 1 || reader.page + n > reader.pages.pageCount)
    }
    #endif
}
