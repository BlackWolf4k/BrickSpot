import BrickParts
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the import is doing right now.
public struct ImportProgress: Sendable {
    public enum Stage: Sendable { case readingPages, findingPieces, saving }
    public let stage: Stage
    /// Overall, from 0 to 1.
    public let fraction: Double
    public var step: Int?
    public var stepCount: Int?
    /// What was just found: a part at first, later the model at each step with its new pieces lit up.
    public var picture: CGImage?
}

/// Turns a manual into a `ManualIndex`, which takes about a minute.
public enum ManualImporter {
    /// A manual that is still being read. Everything but the drawings is known within a few seconds; those follow page by page, in building order.
    public struct Reading: Sendable {
        /// What is known so far. Later ones only add drawings.
        public let index: ManualIndex
        /// Pages whose drawings are still to come.
        public let unread: Set<Int>
    }

    #if !RELEASE
    /// Reads a manual and saves what comes out, so that this has to be done only once.
    public static func run(_ url: URL, library: PartLibrary? = nil, progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }) throws -> ManualIndex {
        let index = try read(url, library: library, progress: progress)
        progress(ImportProgress(stage: .saving, fraction: 0.96))
        try index.save(for: url)
        progress(ImportProgress(stage: .saving, fraction: 1))
        return index
    }
    #endif

    /// Reads a manual and saves nothing. `progress` is called from background threads; `early` gets what is known in the meantime, for whoever does
    /// not want to wait. Stops early with `CancellationError` when the surrounding task is cancelled.
    /// With a `library` of exact shapes many more pieces are told apart; without one, shapes are read from the pictures in the manual.
    @discardableResult
    public static func read(_ url: URL, library: PartLibrary? = nil, progress: (@Sendable (ImportProgress) -> Void)? = nil, early: ((Reading) -> Void)? = nil) throws -> ManualIndex {
        let source = try ManualSource(url: url)
        let structure = ManualStructure.read(source) { progress?(ImportProgress(stage: .readingPages, fraction: 0.3 * $0, picture: $1?.cutout())) }
        try Task.checkCancellation()
        guard !structure.inventory.isEmpty, structure.steps.buildPages != nil else { throw ManualError.notAManual(url) }

        let recognizer = Recognizer(structure, library: library), shown = recognizer.pictures, models = recognizer.models
        let needs = structure.needs, stepCount = structure.steps.stepNumbers.max() ?? 0
        var steps: [Int: [Int]] = [:]
        for (step, list) in needs { for n in list { steps[n.entry, default: []].append(step) } }
        let images = Parallel.map(shown.count) { shown[$0].png() }
        let elements = structure.inventory.indices.map { i in
            let e = structure.inventory[i], color = shown[i].mainColor
            return ManualIndex.Element(id: i, number: e.elementID ?? "", quantity: e.quantity, name: PartName.describe(models[i], color: color), color: color,
                                       picture: images[i], steps: (steps[i] ?? []).sorted())
        }
        var spots: [Int: [ManualIndex.Spot]] = [:]
        for p in structure.parts { if let m = p.match { spots[p.part.page, default: []].append(.init(rect: p.part.rect, element: m.entry, quantity: p.part.quantity, step: p.step)) } }
        for (i, e) in structure.inventory.enumerated() { spots[e.page, default: []].append(.init(rect: e.rect, element: i, quantity: e.quantity, step: nil)) }
        let fingerprint = ManualIndex.fingerprint(of: url) ?? ""
        var found: [Int: [ManualIndex.Drawing]] = [:]
        /// Everything that is known, except for the drawings of some pages.
        func index(without unread: Set<Int> = []) -> ManualIndex {
            let pages = Dictionary(uniqueKeysWithValues: Set(spots.keys).union(found.keys).map { ($0, ManualIndex.Page(spots: spots[$0] ?? [], drawings: unread.contains($0) ? [] : found[$0] ?? [])) })
            return ManualIndex(version: ManualIndex.currentVersion, source: fingerprint, elements: elements, pages: pages, stepCount: stepCount, bags: structure.steps.bags)
        }

        let drawings = structure.drawings(source)
        try Task.checkCancellation()
        var left = Dictionary(drawings.map { ($0.page, 1) }, uniquingKeysWith: +)
        early?(Reading(index: index(), unread: Set(left.keys)))
        try recognizer.indexer().run(drawings) { report in
            let r = report.indexed, page = r.drawing.page
            found[page, default: []].append(.init(r))
            left[page] = left[page].flatMap { $0 > 1 ? $0 - 1 : nil }
            if let early, left[page] == nil { early(Reading(index: index(without: Set(left.keys)), unread: Set(left.keys))) }
            guard let progress else { return }
            // Only finished steps make a pleasant flip-book; sub-builds would jump around.
            let isMain = !r.drawing.isCallout && r.drawing.part == 99
            progress(ImportProgress(stage: .findingPieces, fraction: 0.32 + 0.63 * Double(report.number + 1) / Double(drawings.count), step: r.drawing.step, stepCount: stepCount,
                                    picture: isMain ? preview(report.analysis.drawing, r) : nil))
        }
        try Task.checkCancellation()
        return index()
    }

    /// A small picture of the drawing for the progress view: the pieces of its step glow.
    private static func preview(_ d: Drawing, _ r: IndexedDrawing) -> CGImage? {
        let w = r.drawing.width, h = r.drawing.height, k = max(1, max(w, h) / 360)
        let sw = w / k, sh = h / k
        guard sw > 8, sh > 8 else { return nil }
        var raw = [UInt8](repeating: 0, count: sw * sh * 4)
        for y in 0..<sh { for x in 0..<sw {
            // Average the block so that thin lines survive the shrinking.
            var red = 0, green = 0, blue = 0, solid = 0, fresh = 0
            for yy in (y * k)..<(y * k + k) { for xx in (x * k)..<(x * k + k) {
                let i = yy * w + xx, v = Int(r.pieceOfPixel[i])
                let p = d.bitmap.pixels[i]
                guard v >= 0 || p.distance(to: d.background) > 24 else { continue }
                red += Int(p.r); green += Int(p.g); blue += Int(p.b); solid += 1
                if v >= 0 { fresh += 1 }
            } }
            guard solid > 0 else { continue }
            let j = (y * sw + x) * 4, alpha = Double(solid) / Double(k * k), glow = Double(fresh) / Double(solid)
            func mix(_ v: Int, _ to: Double) -> UInt8 { let own = Double(v) / Double(solid); return UInt8(min(255, (own + (to - own) * 0.55 * glow) * alpha)) }
            raw[j] = mix(red, 0); raw[j + 1] = mix(green, 181); raw[j + 2] = mix(blue, 255); raw[j + 3] = UInt8(alpha * 255)
        } }
        return image(raw, sw, sh)
    }

    fileprivate static func image(_ premultiplied: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(premultiplied) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension PartPicture {
    /// The part on a clear background.
    func cutout() -> CGImage? {
        var raw = [UInt8](repeating: 0, count: bitmap.width * bitmap.height * 4)
        for i in mask.indices where mask[i] { raw[i * 4] = bitmap.pixels[i].r; raw[i * 4 + 1] = bitmap.pixels[i].g; raw[i * 4 + 2] = bitmap.pixels[i].b; raw[i * 4 + 3] = 255 }
        return ManualImporter.image(raw, bitmap.width, bitmap.height)
    }

    func png() -> Data {
        let out = NSMutableData()
        guard let image = cutout(),
              let target = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(target, image, nil)
        CGImageDestinationFinalize(target)
        return out as Data
    }
}
