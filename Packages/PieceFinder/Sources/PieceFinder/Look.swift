import Foundation
import simd

/// One look at the table, ready to be searched.
public struct Look: Sendable {
    public private(set) var scene: SearchScene
    let source: Plastic.Light
    /// How the light falls on the table, which changes the look of all colours.
    public let light: TableLight
    /// The colours of the same table in room light, if this look is with flash, and how that light falls.
    private let second: (kinds: Field<UInt16>, light: TableLight)?
    /// The whole look at it in room light, in a box because a look cannot hold another one itself.
    private let partner: Partner?
    private final class Partner: Sendable { let look: Look; init(_ look: Look) { self.look = look } }
    var inRoomLight: Look? { partner?.look }
    private let kept = Kept<Int, Evidence>(), speeches = Kept<Int, Speech>()
    /// Where clear parts were found in it, which matters for smaller ones as well.
    let clear = Kept<Int, [Sighting]>()
    /// Outlines of the cables in it, by part.
    let cables = Kept<Int, [[SIMD2<Float>]]>()

    /// A photo with flash shows shapes and colours most truly. `camera` says how it was held; see `Finder.survey`. A `room` look at the same table
    /// from the same place helps to tell colours apart: right below the camera, level faces mirror the flash, and everywhere two pictures say more
    /// than one.
    /// `light` is how it falls on the table; see `Finder.light`.
    public init(_ photo: Photo, isFlash: Bool, camera: TableCamera, room: Look? = nil, light: TableLight = TableLight()) {
        scene = SearchScene(photo, camera: camera)
        source = isFlash ? .flash : .room
        self.light = light
        if isFlash, var room, room.source == .room, room.scene.camera == camera, room.scene.width == scene.width, room.scene.height == scene.height {
            room.scene.compare(with: scene); scene.compare(with: room.scene)
            second = (room.scene.table.kinds, room.light); partner = Partner(room)
        } else { second = nil; partner = nil }
    }

    /// How far to each side of straight down the flash is mirrored, in radians.
    private static let glare: Float = 0.15

    /// What a pixel says about a colour, by its kind: in the picture itself and in the second one, near the mirrored flash and elsewhere.
    private struct Speech: Sendable {
        let first: Field<Int8>, second: Field<Int8>, firstMirrored: Field<Int8>, secondMirrored: Field<Int8>

        init(_ own: [Float], _ other: [Float]?) {
            func bytes(_ v: [Float], _ low: Float, _ weight: Float) -> Field<Int8> { Field(v.map { Int8((max(low, min(1.2, $0)) * weight * Evidence.steps).rounded()) }) }
            first = bytes(own, other == nil ? -2.5 : -2, 1)
            // As learned from pieces whose colour is known.
            second = bytes(other ?? [], -2, 0.5); firstMirrored = bytes(other == nil ? [] : own, -2, 0.4); secondMirrored = bytes(other ?? [], -2, 1)
        }
    }

    /// As in `Programs`.
    private struct Mirror { let middle: SIMD2<Float>, reach: Float, width: UInt32, isTwofold: Int32 }

    /// What each kind of pixel says about a colour in some light.
    typealias Tables = (Plastic.Light, TableLight) -> [Float]

    private func speech(for color: Int?, _ tables: Tables) -> Speech {
        speeches[color ?? .min, { Speech(tables(source, light), second.map { tables(.room, $0.light) }) }]
    }

    /// What the pixels say about a colour, or about the plain table when that is nothing.
    func evidence(for color: Int?, _ tables: Tables) -> Evidence {
        kept[color ?? .min, {
            let speech = speech(for: color, tables), values = Field<Int8>(scene.width * scene.height), white = Plastic.index(SIMD3(repeating: 1))
            let mirror = Mirror(middle: scene.center, reach: Self.glare * scene.overhead.focal, width: UInt32(scene.width), isTwofold: second == nil ? 0 : 1)
            let laidOut = scene.bank.laidOut(values, Evidence.range)
            Graphics.shared.run([.init("evidence", [scene.table.kinds, second?.kinds ?? scene.table.kinds, speech.first, speech.second, speech.firstMirrored, speech.secondMirrored, values], mirror, over: (scene.width, scene.height)), laidOut.step])
            return Evidence(values: values, map: laidOut.map, ofTable: Float(Int(speech.first[white]) + (second == nil ? 0 : Int(speech.second[white]))) / Evidence.steps)
        }]
    }

    /// The same for a few pixels only, on average.
    func evidence(for color: Int?, at pixels: [Int], _ tables: Tables) -> Float {
        let speech = speech(for: color, tables), w = scene.width, reach = Self.glare * scene.overhead.focal
        var sum = 0
        for i in pixels {
            let kind = Int(scene.table.kinds[i])
            guard let second else { sum += Int(speech.first[kind]); continue }
            let other = Int(second.kinds[i]), isMirrored = simd_distance(SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5), scene.center) < reach
            sum += isMirrored ? Int(speech.firstMirrored[kind]) + Int(speech.secondMirrored[other]) : Int(speech.first[kind]) + Int(speech.second[other])
        }
        return Float(sum) / Evidence.steps / Float(max(1, pixels.count))
    }
}

/// How much each pixel of a look speaks for a colour: positive for, negative against.
struct Evidence: Sendable {
    static let steps: Float = 32
    /// What counts in the scan, from strongly against to clearly for.
    static let range = SIMD2(Int32(-2 * steps), Int32(0.7 * steps))
    let values: Field<Int8>
    /// The same, laid out for the scan.
    let map: Field<UInt8>
    /// What a pixel of the plain table says.
    let ofTable: Float

    @inline(__always) subscript(_ i: Int) -> Float { Float(values[i]) / Self.steps }
}

/// A piece as found in a look, and how much speaks for it.
struct Sighting: Sendable {
    let part: Int
    var fit: Fit
    var score: Float = 0
}
