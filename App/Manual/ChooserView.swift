import ManualKit
import SwiftUI

/// Asks which part a piece is when the drawing leaves more than one possibility.
struct ChooserView: View {
    /// Best guess first.
    let likely: [ManualIndex.Element]
    /// Everything else it could be, for when no guess is right.
    let others: [ManualIndex.Element]
    let choose: (ManualIndex.Element) -> Void
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which piece is it?").font(.headline)
            if showsAll {
                ScrollView { grid(likely + others, columns: 4) }
                    .frame(height: 360)
            } else {
                grid(Array(likely.prefix(9)), columns: min(3, max(1, likely.count)))
                if !others.isEmpty { Button("None of these…") { showsAll = true }.buttonStyle(.link) }
            }
        }
        .padding(14)
        .fixedSize()
    }

    private func grid(_ elements: [ManualIndex.Element], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(118), spacing: 8), count: columns), spacing: 8) {
            ForEach(elements) { element in
                Button { choose(element) } label: { ChoiceTile(element: element) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(element.name)
            }
        }
    }
}

private struct ChoiceTile: View {
    let element: ManualIndex.Element
    @State private var isOver = false

    var body: some View {
        VStack(spacing: 4) {
            PartImage(element: element)
                .padding(10)
                .frame(width: 118, height: 78)
                .background(Theme.paper, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.highlight, lineWidth: isOver ? 3 : 0) }
            Text(element.name)
                .font(.caption)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        // Otherwise long names make the whole question wider.
        .frame(width: 118)
        .contentShape(.rect)
        .onHover { isOver = $0 }
        .animation(.easeOut(duration: 0.1), value: isOver)
    }
}
