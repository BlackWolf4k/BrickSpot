import Foundation
import simd

/// One look at the table, ready to be searched.
public struct Look: Sendable {
    public let scene: SearchScene
    let source: Plastic.Light
    /// How the light falls on the table, which changes the look of all colours.
    public let light: TableLight
    /// The colours of the same table in room light, if this look is with flash, and how that light falls.
    private let second: (kinds: [UInt16], light: TableLight)?
    private let kept = Kept<Int, Evidence>(), speeches = Kept<Int, Speech>()

    /// A photo with flash shows shapes and colours most truly. `camera` says how it was held; see `Finder.survey`. A `room` look at the same table
    /// from the same place helps to tell colours apart: right below the camera, level faces mirror the flash, and everywhere two pictures say more
    /// than one.
    /// `light` is how it falls on the table; see `Finder.light`.
    public init(_ photo: Photo, isFlash: Bool, camera: TableCamera, room: Look? = nil, light: TableLight = TableLight()) {
        scene = SearchScene(photo, camera: camera)
        source = isFlash ? .flash : .room
        self.light = light
        if isFlash, let room, room.source == .room, room.scene.camera == camera, room.scene.width == scene.width, room.scene.height == scene.height { second = (room.scene.kinds, room.light) } else { second = nil }
    }

    /// How far to each side of straight down the flash is mirrored, in radians.
    private static let glare: Float = 0.15

    /// What a pixel says about a colour, by its kind: in the picture itself and in the second one, near the mirrored flash and elsewhere.
    private struct Speech: Sendable {
        var first: [Int8], second: [Int8] = [], firstMirrored: [Int8] = [], secondMirrored: [Int8] = []

        init(_ own: [Float], _ other: [Float]?) {
            func bytes(_ v: [Float], _ low: Float, _ weight: Float) -> [Int8] { v.map { Int8((max(low, min(1.2, $0)) * weight * Evidence.steps).rounded()) } }
            first = bytes(own, other == nil ? -2.5 : -2, 1)
            guard let other else { return }
            // As learned from pieces whose colour is known.
            second = bytes(other, -2, 0.5); firstMirrored = bytes(own, -2, 0.4); secondMirrored = bytes(other, -2, 1)
        }
    }

    /// What each kind of pixel says about a colour in some light.
    typealias Tables = (Plastic.Light, TableLight) -> [Float]

    private func speech(for color: Int?, _ tables: Tables) -> Speech {
        speeches[color ?? .min, { Speech(tables(source, light), second.map { tables(.room, $0.light) }) }]
    }

    /// What the pixels say about a colour, or about the plain table when that is nothing.
    func evidence(for color: Int?, _ tables: Tables) -> Evidence {
        kept[color ?? .min, {
            let w = scene.width, h = scene.height, speech = speech(for: color, tables), reach = Self.glare * scene.overhead.focal, middle = scene.center, white = Plastic.index(SIMD3(repeating: 1))
            var out = [Int8](repeating: 0, count: w * h)
            Parallel.rows(h, &out, w) { y, row in
                func fill(_ xs: Range<Int>, _ a: [Int8], _ b: [Int8]) {
                    guard !xs.isEmpty else { return }
                    scene.kinds.withUnsafeBufferPointer { first in a.withUnsafeBufferPointer { a in
                        guard let second else { for x in xs { row[x] = a[Int(first[y * w + x])] }; return }
                        second.kinds.withUnsafeBufferPointer { second in b.withUnsafeBufferPointer { b in for x in xs { row[x] = a[Int(first[y * w + x])] &+ b[Int(second[y * w + x])] } } }
                    } }
                }
                let dy = Float(y) + 0.5 - middle.y, half = second == nil ? 0 : sqrt(max(0, reach * reach - dy * dy)), x0 = max(0, min(w, Int(middle.x - half))), x1 = half > 0 ? max(x0, min(w, Int(middle.x + half))) : x0
                fill(0..<x0, speech.first, speech.second); fill(x0..<x1, speech.firstMirrored, speech.secondMirrored); fill(x1..<w, speech.first, speech.second)
            }
            return Evidence(values: out, map: scene.colorMap(out), ofTable: Float(Int(speech.first[white]) + (second == nil ? 0 : Int(speech.second[white]))) / Evidence.steps)
        }]
    }

    /// The same for a few pixels only, on average.
    func evidence(for color: Int?, at pixels: [Int], _ tables: Tables) -> Float {
        let speech = speech(for: color, tables), w = scene.width, reach = Self.glare * scene.overhead.focal
        var sum = 0
        for i in pixels {
            guard let second else { sum += Int(speech.first[Int(scene.kinds[i])]); continue }
            let isMirrored = simd_distance(SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5), scene.center) < reach
            sum += isMirrored ? Int(speech.firstMirrored[Int(scene.kinds[i])]) + Int(speech.secondMirrored[Int(second.kinds[i])]) : Int(speech.first[Int(scene.kinds[i])]) + Int(speech.second[Int(second.kinds[i])])
        }
        return Float(sum) / Evidence.steps / Float(max(1, pixels.count))
    }
}

/// How much each pixel of a look speaks for a colour: positive for, negative against.
struct Evidence: Sendable {
    static let steps: Float = 32
    let values: [Int8]
    /// The same, laid out for the scan.
    let map: [UInt8]
    /// What a pixel of the plain table says.
    let ofTable: Float

    subscript(_ i: Int) -> Float { Float(values[i]) / Self.steps }
}

/// A piece as found in a look, and how much speaks for it.
struct Sighting: Sendable {
    let part: Int
    var fit: Fit
    var score: Float = 0
}
