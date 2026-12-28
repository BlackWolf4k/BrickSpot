import Foundation
import PieceFinder
import simd

/// How a camera stands above the table, remembered between launches.
struct Stand {
    let source: String
    private(set) var camera: TableCamera?
    /// Checked since the camera was switched on, and since the last photo.
    var isFresh = false

    /// What is known only holds for live pictures of the same size.
    init(source: String, size: PictureSize) {
        self.source = source
        if let v: [Double] = Settings.value("Stand \(source)"), v.count == 7, v[1] * 2 == Double(size.width), v[2] * 2 == Double(size.height) {
            let f = v.map(Float.init)
            camera = TableCamera(focal: f[0], center: SIMD2(f[1], f[2]), up: SIMD3(f[3], f[4], f[5]), distance: f[6])
        }
    }

    mutating func set(_ new: TableCamera) {
        // Every measurement is a little off, so what is known already counts as well.
        var c = new
        if let old = camera, old.center == new.center, !new.isNotably(differentFrom: old, by: 2) {
            c.distance = (old.distance * 0.6 + new.distance * 0.4)
            c.up = simd_normalize(old.up * 0.6 + new.up * 0.4)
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
