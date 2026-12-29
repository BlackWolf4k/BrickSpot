import CoreGraphics
import CoreImage
import CoreVideo
import PieceFinder
import QuartzCore

/// What the search looks through: a camera, or recorded samples of one.
nonisolated protocol TableFeed: AnyObject, Sendable {
    /// Shows the live picture.
    var layer: CALayer { get }
    /// The newest picture; nil while none comes in.
    var frame: CVPixelBuffer? { get }
    var hasFlash: Bool { get }
    /// Focal length of its lens, as if for 35 mm film, if it is known without a photo.
    var equivalentFocal: Float? { get }
    /// How many frames a second it is set to.
    var framesPerSecond: Double { get }
    func start() async
    func stop()
    /// A still, lit by the flash if wanted; nil if it failed.
    func still(flash: Bool) async -> Photo?
}

/// Recorded samples of the live camera, to try everything without one. They lie in the project's `Samples` folder: a frame of the live
/// picture, `<name>_live.jpg`, and a photo with flash of the same moment, `<name>_flash.jpg`.
nonisolated final class SampleFeed: TableFeed, @unchecked Sendable {
    let layer = CALayer()
    let names: [URL]
    private let lock = NSLock()
    private var number = 0, shown: CVPixelBuffer?

    /// Nothing if there are no samples.
    init?() {
        names = ProjectFolder.places("Samples").lazy.map(Self.names).first { !$0.isEmpty } ?? []
        guard !names.isEmpty else { return nil }
        layer.contentsGravity = .resizeAspect
        show(0)
    }

    private static func names(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .map(\.path).filter { $0.hasSuffix("_live.jpg") }.sorted().map { URL(fileURLWithPath: String($0.dropLast("_live.jpg".count))) }
    }

    private static func file(_ name: URL, _ ending: String) -> URL { URL(fileURLWithPath: name.path + ending) }

    var position: Int { lock.withLock { number } }

    /// Turns to another sample; after the last one comes the first.
    func show(_ k: Int) {
        let k = (k % names.count + names.count) % names.count
        guard let image = Photo(contentsOf: Self.file(names[k], "_live.jpg"))?.image() else { return }
        lock.withLock { number = k; shown = Self.buffer(image) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        CATransaction.commit()
    }

    var frame: CVPixelBuffer? { lock.withLock { shown } }
    var hasFlash: Bool { true }
    var equivalentFocal: Float? { nil }
    var framesPerSecond: Double { Capture().framesPerSecond }
    func start() async {}
    func stop() {}

    func still(flash: Bool) async -> Photo? {
        // A real camera takes a moment as well.
        try? await Task.sleep(for: .milliseconds(400))
        return Photo(contentsOf: Self.file(names[position], flash ? "_flash.jpg" : "_live.jpg"))
    }

    #if DEBUG
    /// Changes the live picture as if a piece had been taken away (`share` of the picture, white) or an arm reached in (skin).
    func paint(_ rect: CGRect, _ color: CGColor) {
        guard let image = layer.contents.map({ $0 as! CGImage }) else { return }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(color)
        context.fill(CGRect(x: rect.minX * w, y: (1 - rect.maxY) * h, width: rect.width * w, height: rect.height * h))
        if let new = context.makeImage() { replace(new) }
    }

    /// Puts whatever lies in one place somewhere else; both are shares of the picture.
    func move(_ from: CGRect, to middle: CGPoint) {
        guard let image = layer.contents.map({ $0 as! CGImage }) else { return }
        let w = CGFloat(image.width), h = CGFloat(image.height), part = CGRect(x: from.minX * w, y: from.minY * h, width: from.width * w, height: from.height * h).integral
        guard let piece = image.cropping(to: part) else { return }
        paint(from, CGColor(srgbRed: 0.93, green: 0.92, blue: 0.9, alpha: 1))
        edit { CIImage(cgImage: piece).transformed(by: CGAffineTransform(translationX: middle.x * w - part.width / 2, y: (1 - middle.y) * h - part.height / 2)).composited(over: $0) }
    }

    /// Changes the whole live picture, as if the camera had been moved or paused.
    func edit(_ change: (CIImage) -> CIImage) {
        guard let image = layer.contents.map({ CIImage(cgImage: $0 as! CGImage) }) else { return }
        if let new = CIContext().createCGImage(change(image.clampedToExtent()), from: image.extent) { replace(new) }
    }

    private func replace(_ image: CGImage) {
        lock.withLock { shown = Self.buffer(image) }
        layer.contents = image
    }
    #endif

    private static func buffer(_ image: CGImage) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &out)
        guard let out, CVPixelBufferLockBaseAddress(out, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        let context = CGContext(data: CVPixelBufferGetBaseAddress(out), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(out),
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return out
    }
}
