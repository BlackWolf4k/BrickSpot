import SwiftUI

/// Where things of the live picture are on the screen, when it is shown at `size` after some quarter turns to the right, or a part of it.
nonisolated struct TurnedPicture {
    let turns: Int, size: CGSize
    var zoom = Zoom()

    /// `share` is a place in the picture as the camera takes it, in shares of it from the top left.
    func point(at share: SIMD2<Float>) -> CGPoint {
        let x = CGFloat(share.x), y = CGFloat(share.y)
        let q = switch turns % 4 { case 1: CGPoint(x: 1 - y, y: x); case 2: CGPoint(x: 1 - x, y: 1 - y); case 3: CGPoint(x: y, y: 1 - x); default: CGPoint(x: x, y: y) }
        return CGPoint(x: (q.x - zoom.corner.x) * zoom.scale * size.width, y: (q.y - zoom.corner.y) * zoom.scale * size.height)
    }

    func share(at point: CGPoint) -> SIMD2<Float> {
        let x = Float(point.x / max(1, size.width) / zoom.scale + zoom.corner.x), y = Float(point.y / max(1, size.height) / zoom.scale + zoom.corner.y)
        return switch turns % 4 { case 1: SIMD2(y, 1 - x); case 2: SIMD2(1 - x, 1 - y); case 3: SIMD2(1 - y, x); default: SIMD2(x, y) }
    }
}

/// Lights up the found pieces on top of the live picture, while everything around them steps back.
struct LightsView: View {
    let lights: [Spotter.Light]
    let picture: TurnedPicture
    let isSearching: Bool

    var body: some View {
        ZStack {
            let lit = lights.filter(\.isThere)
            Veil(outlines: lit.map { $0.outline.map(picture.point) })
                .fill(.black.opacity(lit.isEmpty ? 0 : 0.32), style: FillStyle(eoFill: true))
                .animation(.easeOut(duration: 0.25), value: lights)
            ForEach(lights) { light in
                LitPiece(light: light, outline: light.outline.map(picture.point), middle: picture.point(at: light.middle))
                    .transition(.opacity)
            }
            ForEach(lit) { light in
                let middle = picture.point(at: light.middle)
                if !CGRect(origin: .zero, size: picture.size).contains(middle) { RimArrow(middle: middle, room: picture.size) }
            }
            if isSearching { Sweep().transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: isSearching)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Shows at the rim of an enlarged picture in which direction another lit piece lies.
private struct RimArrow: View {
    let middle: CGPoint, room: CGSize

    var body: some View {
        let rim: CGFloat = 22, p = CGPoint(x: min(max(middle.x, rim), room.width - rim), y: min(max(middle.y, rim), room.height - rim))
        Image(systemName: "arrowtriangle.right.fill")
            .font(.system(size: 22))
            .foregroundStyle(Theme.highlight.mix(with: .white, by: 0.4))
            .shadow(color: .black.opacity(0.6), radius: 4)
            .rotationEffect(.radians(atan2(middle.y - p.y, middle.x - p.x)))
            .position(p)
            .accessibilityHidden(true)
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
        let shape = PieceOutline(points: outline), bright = Theme.highlight.mix(with: .white, by: 0.4)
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
        .opacity(!light.isThere ? 0 : light.state == .covered ? 0.3 : isOn ? 1 : 0.5)
        #if !RELEASE
        .overlay { TakenMark(isTaken: !light.isThere).position(middle) }
        #endif
        .animation(.bouncy(duration: 0.35), value: light.state)
        // The ring closes in on the piece, which leads the eye there.
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { isOn = true } }
        .accessibilityHidden(true)
    }
}

#if !RELEASE
/// Shows for a moment that it was noticed when a lit piece is taken.
private struct TakenMark: View {
    let isTaken: Bool
    @State private var isOver = false

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 42, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.black.opacity(0.8), Theme.highlight)
            .shadow(color: .black.opacity(0.4), radius: 8)
            .scaleEffect(isTaken ? 1 : 0.3)
            .opacity(isTaken && !isOver ? 1 : 0)
            .task(id: isTaken) {
                guard isTaken, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                withAnimation(.easeOut(duration: 0.6)) { isOver = true }
            }
    }
}
#endif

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
