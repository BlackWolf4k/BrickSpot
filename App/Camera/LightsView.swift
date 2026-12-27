import SwiftUI

/// Lights up the found pieces on top of the live picture, while everything around them steps back.
struct LightsView: View {
    let lights: [Spotter.Light]
    /// Quarter turns of the picture to the right.
    let turns: Int
    let isSearching: Bool

    var body: some View {
        GeometryReader { room in
            ZStack {
                Veil(outlines: lights.filter { $0.state != .taken }.map { points($0.outline, room.size) })
                    .fill(.black.opacity(lights.isEmpty ? 0 : 0.32), style: FillStyle(eoFill: true))
                    .animation(.easeOut(duration: 0.25), value: lights)
                ForEach(lights) { light in
                    LitPiece(light: light, outline: points(light.outline, room.size), middle: points([light.middle], room.size)[0])
                        .transition(.opacity)
                }
                if isSearching { Sweep().transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.2), value: isSearching)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func points(_ unit: [SIMD2<Float>], _ size: CGSize) -> [CGPoint] {
        unit.map { p in
            let x = CGFloat(p.x), y = CGFloat(p.y)
            let q = switch turns % 4 { case 1: CGPoint(x: 1 - y, y: x); case 2: CGPoint(x: 1 - x, y: 1 - y); case 3: CGPoint(x: y, y: 1 - x); default: CGPoint(x: x, y: y) }
            return CGPoint(x: q.x * size.width, y: q.y * size.height)
        }
    }
}

/// Everything but the found pieces.
private nonisolated struct Veil: Shape {
    let outlines: [[CGPoint]]

    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        for o in outlines { p.addPath(PieceOutline(points: o).path(in: rect)) }
        return p
    }
}

private nonisolated struct PieceOutline: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addLines(points)
        p.closeSubpath()
        return p
    }
}

private struct LitPiece: View {
    let light: Spotter.Light
    let outline: [CGPoint], middle: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var isOn = false

    var body: some View {
        let xs = outline.map(\.x), ys = outline.map(\.y), size = max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
        let shape = PieceOutline(points: outline), bright = Theme.highlight.mix(with: .white, by: 0.4), isTaken = light.state == .taken
        // Small pieces get a ring around them, or they would be easy to miss.
        let ring = max(54, size * 1.5), needsRing = size < 38
        ZStack {
            shape.fill(Theme.highlight.opacity(light.isSure ? 0.42 : 0.14))
            shape.stroke(bright, style: StrokeStyle(lineWidth: 3, lineJoin: .round, dash: light.isSure ? [] : [7, 6]))
                .shadow(color: Theme.highlight, radius: 7)
                .shadow(color: Theme.highlight.opacity(0.7), radius: 14)
            Circle()
                .stroke(bright, style: StrokeStyle(lineWidth: 2.5, dash: light.isSure ? [] : [7, 6]))
                .shadow(color: Theme.highlight, radius: 6)
                .frame(width: ring, height: ring)
                .scaleEffect(isOn || reducesMotion ? 1 : 3.2)
                .opacity(needsRing ? 1 : isOn ? 0 : 0.9)
                .position(middle)
        }
        .opacity(isTaken ? 0 : light.state == .covered ? 0.3 : isOn ? 1 : 0.5)
        .overlay {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 42, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black.opacity(0.8), Theme.highlight)
                .shadow(color: .black.opacity(0.4), radius: 8)
                .scaleEffect(isTaken ? 1 : 0.3)
                .opacity(isTaken ? 1 : 0)
                .position(middle)
        }
        .animation(.bouncy(duration: 0.35), value: light.state)
        // The ring closes in on the piece, which leads the eye there.
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { isOn = true } }
        .accessibilityHidden(true)
    }
}

/// A soft band of light that passes over the table while the search is on.
private struct Sweep: View {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var start = Date.now

    var body: some View {
        if !reducesMotion {
            TimelineView(.animation) { time in
                GeometryReader { room in
                    let t = time.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 1.3) / 1.3, width = room.size.width * 0.22
                    LinearGradient(colors: [.clear, Theme.highlight.opacity(0.32), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: width)
                        .offset(x: -width + (room.size.width + width) * t)
                }
            }
        }
    }
}
