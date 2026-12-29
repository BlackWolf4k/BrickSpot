#if os(macOS) && !RELEASE
import CoreImage
import CoreVideo
import ImageIO
import PieceFinder
import UniformTypeIdentifiers
import os

/// Makes small files of the live picture for a browser, and only when there is something new to see.
nonisolated final class WebPictures: Sendable {
    struct Picture: Sendable { let number: Int, file: Data, glance: Glance, time: ContinuousClock.Instant }

    private let last = OSAllocatedUnfairLock<Picture?>(initialState: nil)
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// Between two looks at the camera, and until a picture is sent again in which nothing seems to have changed. Not everything that does is
    /// large enough to be noticed.
    private static let pause = Duration.milliseconds(45), renewal = Duration.milliseconds(700), patience = Duration.seconds(12)

    /// The next picture after the one with that number, or nothing if there is none for a while.
    @concurrent func next(after number: Int, width: Int, of feed: any TableFeed) async -> Picture? {
        let end = ContinuousClock.now + Self.patience
        while !Task.isCancelled, .now < end {
            let old = last.withLock { $0 }
            // Another browser has just asked the same.
            if let old, old.number > number, old.time.duration(to: .now) < .milliseconds(120) { return old }
            if let frame = feed.frame, let glance = Glance(frame) {
                let isNew = if let old, old.number == number { glance != old.glance && (old.time.duration(to: .now) > Self.renewal || abs(glance.brightness - old.glance.brightness) > 0.004 || glance.changes(since: old.glance).contains(true)) } else { true }
                if isNew, let file = file(frame, width: width) {
                    let new = Picture(number: max(number, old?.number ?? 0) + 1, file: file, glance: glance, time: .now)
                    last.withLock { $0 = new }
                    return new
                }
            }
            try? await Task.sleep(for: Self.pause)
        }
        return nil
    }

    private func file(_ frame: CVPixelBuffer, width: Int) -> Data? {
        let image = CIImage(cvPixelBuffer: frame), k = min(1, CGFloat(width) / image.extent.width)
        return autoreleasepool {
            context.jpegRepresentation(of: image.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.72])
        }
    }

    /// A page of the manual.
    @concurrent static func jpeg(_ image: CGImage) async -> Data? { file(image, .jpeg, quality: 0.9) }

    static func file(_ image: CGImage, _ type: UTType, quality: Double = 1) -> Data? {
        let out = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? out as Data : nil
    }
}
#endif
