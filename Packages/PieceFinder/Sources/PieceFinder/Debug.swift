import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// Pictures for looking at what the search does, used by the command line tool only.
public enum Debug {
    public static func write(_ image: CGImage?, to url: URL) {
        guard let image, let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(target, image, nil)
        CGImageDestinationFinalize(target)
    }

    static func gray(_ p: Plane, from low: Float, to high: Float) -> CGImage? {
        Photo(width: p.width, height: p.height, pixels: p.values.map { v in let g = UInt8(max(0, min(255, (v - low) / (high - low) * 255))); return SIMD4(g, g, g, 255) }).image()
    }

    /// The scene with even light, and its brightness steps.
    public static func scene(_ s: TableScene, to folder: URL, name: String) {
        write(Photo(width: s.width, height: s.height, pixels: s.colors.map { c in let v = simd_clamp(c * 220, SIMD3(repeating: 0), SIMD3(repeating: 255)); return SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255) }).image(), to: folder.appending(path: "\(name)_even.png"))
        write(gray(s.tone, from: -3.7, to: 0.4), to: folder.appending(path: "\(name)_tone.png"))
    }
}

extension SearchScene {
    func picture() -> Photo {
        Photo(width: width, height: height, pixels: table.colors.map { c in let v = simd_clamp(c * 225, SIMD3(repeating: 0), SIMD3(repeating: 255)); return SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255) })
    }
}

extension Photo {
    mutating func mark(_ p: SIMD2<Float>, _ c: SIMD4<UInt8>, _ r: Int) {
        let x = Int(p.x), y = Int(p.y)
        for b in -r...r { for a in -r...r where x + a >= 0 && y + b >= 0 && x + a < width && y + b < height { pixels[(y + b) * width + x + a] = c } }
    }
}

extension Debug {
    /// One line per sighting with all its traits, for learning the weights.
    public static func traits(_ finder: Finder, _ look: Look, _ id: Int, _ number: String) {
        let k = finder.parts.firstIndex { $0.id == id }!, part = finder.parts[k]
        guard let shape = part.shape else { return }
        let evidence = finder.evidence(part.color, look.light), scene = look.scene
        for s in finder.sightings(k, in: look, Kept()) {
            let f = s.fit, q = scene.photoPoint(f.view.middle + scene.center), m = f.marks
            print(String(format: "FOUND %@ %.0f %.0f %.3f %.1f %.1f %d %.3f 0 0 0 %.1f %.1f %.3f ", number, q.x, q.y, m.share, m.total, m.best, f.pose, s.score, simd_length(f.tilt) * 180 / .pi, f.rise, shape.poses[f.pose].chance)
                + scene.traits(f.view, shape, f.placement, evidence).values.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
    }
}

extension TableScene {
    /// Average colour of a few pixels, relative to the table.
    public func color(around x: Int, _ y: Int) -> SIMD3<Float> {
        var sum = SIMD3<Float>.zero
        for b in -1...1 { for a in -1...1 { sum += colors[(y + b) * width + x + a] } }
        return sum / 9
    }
}
