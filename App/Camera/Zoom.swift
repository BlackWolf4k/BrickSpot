import CoreGraphics

/// The part of the live picture that is shown, for a closer look at the bricks.
nonisolated struct Zoom: Equatable {
    /// More would only show single pixels.
    static let most: CGFloat = 8

    /// How much larger everything is than in the whole picture.
    private(set) var scale: CGFloat = 1
    /// The top left corner of the part, in shares of the whole picture.
    private(set) var corner = CGPoint.zero

    var isOn: Bool { scale > 1 }

    /// Makes everything `k` times as large. Whatever lies at the `place` stays there, which is given in shares of what is shown.
    mutating func enlarge(by k: CGFloat, at place: CGPoint) {
        let old = scale
        scale = min(Self.most, max(1, old * k))
        let gain = 1 / old - 1 / scale
        show(from: CGPoint(x: corner.x + place.x * gain, y: corner.y + place.y * gain))
    }

    /// Moves everything along, by shares of what is shown.
    mutating func move(by d: CGSize) { show(from: CGPoint(x: corner.x - d.width / scale, y: corner.y - d.height / scale)) }

    /// Nothing but the picture is ever shown.
    private mutating func show(from p: CGPoint) {
        let last = 1 - 1 / scale
        corner = CGPoint(x: min(last, max(0, p.x)), y: min(last, max(0, p.y)))
    }
}
