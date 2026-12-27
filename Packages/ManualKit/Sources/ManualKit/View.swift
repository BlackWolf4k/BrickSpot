import Foundation

/// The fixed viewing angle of LEGO building instructions, measured from the parts boxes.
///
/// Vectors are bitmap pixels (y down, 150 dpi) per millimetre of real plastic at parts-box size.
enum View {
    /// Away from the viewer to the right.
    static let a = SIMD2<Float>(2.1575, -0.8725)
    /// Towards the viewer to the right.
    static let b = SIMD2<Float>(1.5025, 1.2288)
    /// Straight up.
    static let c = SIMD2<Float>(0, -2.336)

    static let stud: Float = 8
    static let plate: Float = 3.2
    static let studRadius: Float = 2.4
    static let studHeight: Float = 1.7

    /// Building drawings are printed this much larger than the parts boxes.
    static let drawingScale: Float = 1.43
}
