import Foundation
import simd

/// One look at the table, ready to be searched.
public struct Look: Sendable {
    public let scene: SearchScene
    let light: Plastic.Light

    /// A photo with flash shows shapes and colours most truly. `camera` says how it was held; see `Finder.survey`.
    public init(_ photo: Photo, isFlash: Bool, camera: TableCamera) {
        scene = SearchScene(photo, camera: camera)
        light = isFlash ? .flash : .room
    }
}

/// A piece as found in a look, and how much speaks for it.
struct Sighting: Sendable {
    let part: Int
    var fit: Fit
    var score: Float = 0
}
