import ManualKit
import SwiftUI

/// Just the manual. Everything else only shows up when the pointer asks for it.
struct ManualSide: View {
    let reader: Reader
    @Environment(AppModel.self) private var model

    var body: some View {
        SpreadView(reader: reader, isActive: model.target == nil) { target, origin in model.look(for: target, from: origin) }
            .overlay { GeometryReader { window in if let hover = reader.hover { PieceTag(hover: hover, window: window.size) } } }
            .overlay(alignment: .leading) { TurnHint(symbol: "chevron.left", isVisible: reader.turningSide == .left) }
            .overlay(alignment: .trailing) { TurnHint(symbol: "chevron.right", isVisible: reader.turningSide == .right) }
            .overlay(alignment: .bottom) { PageSlider(reader: reader) }
            .animation(.easeOut(duration: 0.12), value: reader.hover)
    }
}

/// Name of the piece under the pointer.
private struct PieceTag: View {
    let hover: Reader.Hover
    let window: CGSize

    var body: some View {
        let isAbove = hover.rect.minY > 54
        VStack(spacing: 1) {
            Text(hover.title).fontWeight(.semibold)
            Text(hover.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
        // A frame without size lets the tag grow away from the piece, whatever its length.
        .frame(width: 0, height: 0, alignment: isAbove ? .bottom : .top)
        .position(x: min(max(hover.rect.midX, 120), window.width - 120), y: isAbove ? hover.rect.minY - 10 : min(hover.rect.maxY + 10, window.height - 50))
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
            .glassEffect(.regular, in: .circle)
            .padding(12)
            .opacity(isVisible ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: isVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Leafs through the manual; appears at the bottom edge.
private struct PageSlider: View {
    let reader: Reader
    @State private var isSliding = false
    @State private var isOver = false

    var body: some View {
        let isVisible = reader.isNearBottom || isSliding || isOver
        HStack(spacing: 14) {
            Text(reader.title(ofSpread: reader.spread))
                .fontWeight(.semibold)
                .frame(width: 110, alignment: .leading)
            Slider(value: Binding { Double(reader.spread) } set: { reader.show(Int($0.rounded())) }, in: 0...Double(max(1, reader.layout.spreadCount - 1))) { isSliding = $0 }
                .controlSize(.small)
                .accessibilityLabel("Page")
            Text(reader.layout.spread(reader.spread).pages.map(String.init).joined(separator: "–") + " of \(reader.layout.pageCount)")
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .trailing)
        }
        .monospacedDigit()
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: 640)
        .glassEffect(.regular, in: .capsule)
        .padding(14)
        .onHover { isOver = $0 }
        .opacity(isVisible ? 1 : 0)
        .offset(y: isVisible ? 0 : 8)
        .animation(.easeOut(duration: 0.18), value: isVisible)
        .allowsHitTesting(isVisible)
    }
}
