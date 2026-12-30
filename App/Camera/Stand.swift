import Foundation
import PieceFinder
import simd

/// How a camera stands above the table, as measured by the pieces in its pictures. What is remembered from the last launch only makes that quicker.
struct Stand {
    let source: String
    private(set) var camera: TableCamera?
    /// Whether enough pieces agreed on it.
    private(set) var isSure = false
    /// Whether the camera may have been moved since then, so that this has to be checked before anything is searched.
    private(set) var isInDoubt = true
    /// Whether a photo with flash has told it since then. Its edges are the sharpest.
    private(set) var isExact = false
    /// Measured with all care since then, and since the last photo.
    var isFresh = false
    /// Grows whenever the camera may have been moved, so that a measurement can tell whether it is still about the same table.
    private(set) var era = 0

    /// What is known only holds for live pictures of the same size.
    init(source: String, size: PictureSize) {
        self.source = source
        if let v: [Double] = Settings.value("Stand \(source)"), v.count == 7, v[1] * 2 == Double(size.width), v[2] * 2 == Double(size.height) {
            let f = v.map(Float.init)
            camera = TableCamera(focal: f[0], center: SIMD2(f[1], f[2]), up: SIMD3(f[3], f[4], f[5]), distance: f[6])
        }
    }

    /// The camera may have been moved.
    mutating func doubt() { isInDoubt = true; isExact = false; isFresh = false; era += 1 }

    /// Takes over what a picture has told; nothing if that was not enough to go by.
    mutating func set(_ new: Survey?, isFlash: Bool) {
        isInDoubt = false
        guard let new else { return }
        isSure = new.isSure
        let wasExact = isExact
        if isFlash, isSure { isExact = true }
        // The quick check only says that nothing has changed.
        if new.camera == camera { return }
        var c = new.camera
        if let old = camera, old.center == c.center, !c.isNotably(differentFrom: old, by: 2) {
            // Shadows blur many edges in room light, so that it has nothing to add to what a photo with flash has told, nor the other way round.
            if wasExact, !isFlash { return }
            // Every measurement is a little off, so among equals, what is known already counts as well.
            if wasExact || !isFlash {
                c.distance = (old.distance * 0.6 + c.distance * 0.4)
                c.up = simd_normalize(old.up * 0.6 + c.up * 0.4)
            }
        }
        camera = c
        isFresh = true
        Settings.set([c.focal, c.center.x, c.center.y, c.up.x, c.up.y, c.up.z, c.distance].map(Double.init), for: "Stand \(source)")
    }
}

extension TableCamera {
    /// Enough to put the search off.
    nonisolated func isNotably(differentFrom other: TableCamera, by k: Float = 1) -> Bool {
        abs(distance / other.distance - 1) > 0.01 * k || simd_distance(up, other.up) > 0.015 * k
    }
}
