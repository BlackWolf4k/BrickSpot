import ImageIO
import ManualKit
import SwiftUI

/// The few colours the app adds to the manual.
enum Theme {
    /// Marks pieces and everything one can press. The manual itself uses red and green for its own hints, and no brick here is this blue.
    static let highlight = Color(red: 0, green: 0.71, blue: 1)
    /// The same for layers, and a lighter one for borders.
    static let highlightCG = CGColor(srgbRed: 0, green: 0.71, blue: 1, alpha: 1), borderCG = CGColor(srgbRed: 0.35, green: 0.81, blue: 1, alpha: 1)
    /// Paper colour of the building pages. Part pictures are drawn to be seen on it.
    static let paper = Color(red: 136 / 255, green: 144 / 255, blue: 147 / 255)
}

/// Outline given in the unit square, stretched to the frame.
nonisolated struct UnitOutline: Shape {
    private let unit: Path

    init(path: CGPath) { unit = Path(path) }

    func path(in rect: CGRect) -> Path {
        unit.applying(CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY))
    }
}

extension ManualIndex.Element {
    /// The part as drawn in the manual.
    var image: CGImage? { CGImageSourceCreateWithData(picture as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
}

/// A part as drawn in the manual.
struct PartImage: View {
    let element: ManualIndex.Element

    var body: some View {
        if let image = element.image {
            ManualImage(image: image)
                .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                .accessibilityLabel(element.name)
        }
    }
}

/// Artwork from the manual, stretched to its frame.
struct ManualImage: View {
    let image: CGImage

    var body: some View {
        #if DEBUG
        // `-blank yes` leaves it out, for screenshots that go anywhere else.
        if Settings.argument("blank") != nil { Color.gray } else { Image(decorative: image, scale: 1).resizable().interpolation(.high) }
        #else
        Image(decorative: image, scale: 1).resizable().interpolation(.high)
        #endif
    }
}
