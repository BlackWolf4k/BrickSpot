import CoreGraphics
import Foundation

/// Paints manual pages in the background and keeps the recent ones.
nonisolated final class PageStore: @unchecked Sendable {
    /// A painted page with the colour of its outer edge, which the window continues around it.
    final class Painted: Sendable {
        let image: CGImage
        let edge: CGColor
        init(image: CGImage, edge: CGColor) { self.image = image; self.edge = edge }
    }

    let pageCount: Int
    /// Size of the first page; the pages of a manual are all alike.
    let pageSize: CGSize
    private let url: URL
    /// Only asked for page sizes: a document keeps all the pictures it ever painted, so every page is painted from a document of its own.
    private let document: CGPDFDocument
    private let cache = NSCache<NSString, Painted>()
    private let queue = DispatchQueue(label: "brickspot.pages", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var waiting: [String: [CheckedContinuation<Painted?, Never>]] = [:]

    init?(url: URL) {
        guard let document = CGPDFDocument(url as CFURL), document.isUnlocked, let first = document.page(at: 1) else { return nil }
        self.url = url
        self.document = document
        pageCount = document.numberOfPages
        pageSize = first.getBoxRect(.cropBox).size
        cache.totalCostLimit = 500_000_000
    }

    func box(of page: Int) -> CGRect { document.page(at: page)?.getBoxRect(.cropBox) ?? CGRect(origin: .zero, size: pageSize) }

    /// The page if it has been painted at this width before.
    func ready(_ page: Int, width: Int) -> Painted? { cache.object(forKey: "\(page)-\(width)" as NSString) }

    func paint(_ page: Int, width: Int) async -> Painted? {
        if let known = ready(page, width: width) { return known }
        let key = "\(page)-\(width)"
        return await withCheckedContinuation { continuation in
            // Whoever asks for a page that is already being painted simply waits for it.
            let isFirst = lock.withLock { () -> Bool in
                waiting[key, default: []].append(continuation)
                return waiting[key]!.count == 1
            }
            guard isFirst else { return }
            queue.async { [self] in
                let painted = autoreleasepool { draw(page, width: width) }
                if let painted { cache.setObject(painted, forKey: key as NSString, cost: painted.image.bytesPerRow * painted.image.height) }
                for c in lock.withLock({ waiting.removeValue(forKey: key) ?? [] }) { c.resume(returning: painted) }
            }
        }
    }

    // MARK: Thumbnails

    private static let thumbnailWidth = 360
    private var thumbnails: [Int: Painted] = [:]
    private var hasThumbnails = false

    /// Small versions of all pages, so that leafing through the manual never shows an empty page; first those near the open one. Three at a time,
    /// because the camera and the search start up at the same moment.
    func paintThumbnails(around page: Int) {
        guard lock.withLock({ defer { hasThumbnails = true }; return !hasThumbnails }) else { return }
        let order = (1...max(1, pageCount)).sorted { abs($0 - page) < abs($1 - page) }, painters = 3
        for n in 0..<painters {
            DispatchQueue.global(qos: .utility).async { [self] in
                for i in stride(from: n, to: order.count, by: painters) { autoreleasepool {
                    if let t = draw(order[i], width: Self.thumbnailWidth) { lock.withLock { thumbnails[order[i]] = t } }
                } }
            }
        }
    }

    func thumbnail(_ page: Int) -> Painted? { lock.withLock { thumbnails[page] } }

    private func draw(_ number: Int, width: Int) -> Painted? {
        guard let page = CGPDFDocument(url as CFURL)?.page(at: number) else { return nil }
        let box = page.getBoxRect(.cropBox), scale = CGFloat(width) / box.width, height = Int((box.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        #if DEBUG
        // `-blank yes` leaves out all artwork, for screenshots that go anywhere else.
        if CommandLine.arguments.contains("-blank") {
            context.setFillColor(CGColor(srgbRed: 136 / 255, green: 144 / 255, blue: 147 / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage().map { Painted(image: $0, edge: CGColor(srgbRed: 136 / 255, green: 144 / 255, blue: 147 / 255, alpha: 1)) }
        }
        #endif
        context.interpolationQuality = .high
        // To the full height of the picture; a row that is only partly covered would show up as a pale line.
        context.scaleBy(x: scale, y: CGFloat(height) / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        guard let image = context.makeImage(), let data = context.data else { return nil }
        return Painted(image: image, edge: edgeColor(data, width, height, context.bytesPerRow))
    }

    /// The typical colour along the page's edge.
    private func edgeColor(_ data: UnsafeMutableRawPointer, _ w: Int, _ h: Int, _ rowBytes: Int) -> CGColor {
        let p = data.assumingMemoryBound(to: UInt8.self)
        var channels: [[UInt8]] = [[], [], []]
        func take(_ x: Int, _ y: Int) { for c in 0..<3 { channels[c].append(p[y * rowBytes + x * 4 + c]) } }
        for x in stride(from: 0, to: w, by: 9) { take(x, 1); take(x, h - 2) }
        for y in stride(from: 0, to: h, by: 9) { take(1, y); take(w - 2, y) }
        let m = channels.map { v in CGFloat(v.sorted()[v.count / 2]) / 255 }
        return CGColor(srgbRed: m[2], green: m[1], blue: m[0], alpha: 1)
    }
}
