import CoreGraphics
import Foundation

/// Everything the app needs to know which part is under the pointer, on any page of a manual.
public struct ManualIndex: Codable, Sendable {
    /// Raised whenever recognition changes, so old files are rebuilt instead of trusted.
    public static let currentVersion = 6

    /// One entry of the parts list at the back of the manual.
    public struct Element: Codable, Sendable, Hashable, Identifiable {
        public let id: Int
        /// The number LEGO prints under the part, which identifies shape and colour together.
        public let number: String
        /// How many the whole model needs.
        public let quantity: Int
        /// Plain description such as "Dark grey plate 2 × 4".
        public let name: String
        public let color: RGB
        /// The part as drawn in the manual, as PNG with a clear background.
        public let picture: Data
        /// Steps that call for this part, in order.
        public let steps: [Int]
    }

    /// A printed picture of a single part, in a parts box or in the parts list.
    public struct Spot: Codable, Sendable, Hashable {
        public let rect: CGRect
        public let element: Int
        public let quantity: Int
        /// Building step, or nil in the parts list.
        public let step: Int?
    }

    /// One piece that a step adds, in one of its drawings.
    public struct Piece: Codable, Sendable, Hashable {
        /// Elements from the step's parts box this could be, best first.
        public let candidates: [Int]
        public let isCertain: Bool
        /// Pieces with the same number are the same physical piece in different drawings.
        public let identity: Int
        /// What can be seen of it, as closed lines; packed.
        let outline: Data
    }

    public struct Drawing: Codable, Sendable {
        public let step: Int
        public let rect: CGRect
        public let width: Int
        public let height: Int
        /// Number of the piece at each pixel, row by row from the top; compressed.
        let map: Data
        public let pieces: [Piece]
    }

    public struct Page: Codable, Sendable {
        public let spots: [Spot]
        public let drawings: [Drawing]
    }

    public let version: Int
    /// Fingerprint of the PDF this was made from.
    public let source: String
    public let elements: [Element]
    /// Keyed by page number, starting at 1.
    public let pages: [Int: Page]
    public let stepCount: Int
    /// The first step of every numbered bag of parts, in the order they are opened; empty if the manual does not show their numbers.
    public let bags: [Int]
}

extension ManualIndex.Drawing {
    init(_ d: IndexedDrawing) {
        step = d.drawing.step
        rect = d.drawing.rect
        width = d.drawing.width
        height = d.drawing.height
        map = PieceMap.packed(d.pieceOfPixel)
        pieces = zip(d.pieces, d.outlines).map { .init(candidates: $0.candidates, isCertain: $0.isCertain, identity: $0.origin, outline: Contour.packed($1)) }
    }

    /// Piece per pixel, -1 where there is paper or something built in an earlier step.
    public func pieceMap() -> PieceMap { PieceMap(width: width, height: height, values: PieceMap.unpacked(map, count: width * height)) }
}

/// Which piece covers each pixel of a drawing.
public struct PieceMap: Sendable {
    public let width: Int
    public let height: Int
    public let values: [Int16]

    public subscript(x: Int, y: Int) -> Int? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let v = values[y * width + x]
        return v >= 0 ? Int(v) : nil
    }

    /// Runs of equal values, then general compression: a drawing shrinks to a few kilobytes.
    static func packed(_ v: [Int16]) -> Data {
        var runs: [UInt16] = [], i = 0
        while i < v.count {
            var j = i + 1
            while j < v.count, v[j] == v[i], j - i < Int(UInt16.max) { j += 1 }
            runs.append(UInt16(bitPattern: v[i]))
            runs.append(UInt16(j - i))
            i = j
        }
        let raw = runs.withUnsafeBytes { Data($0) }
        return (try? (raw as NSData).compressed(using: .lzfse) as Data) ?? Data()
    }

    static func unpacked(_ data: Data, count: Int) -> [Int16] {
        var out = [Int16](repeating: -1, count: count)
        guard let raw = try? (data as NSData).decompressed(using: .lzfse) as Data else { return out }
        raw.withUnsafeBytes { bytes in
            let runs = bytes.bindMemory(to: UInt16.self)
            var at = 0
            for k in stride(from: 0, to: runs.count - 1, by: 2) {
                let end = min(count, at + Int(runs[k + 1])), value = Int16(bitPattern: runs[k])
                while at < end { out[at] = value; at += 1 }
            }
        }
        return out
    }
}

#if !RELEASE
extension ManualIndex {
    /// The index is kept next to its manual, so the two travel together.
    public static func fileURL(for manual: URL) -> URL { manual.deletingPathExtension().appendingPathExtension("brickindex") }

    /// Where it goes when the manual's folder cannot be written to.
    static func ownURL(for manual: URL) -> URL? {
        guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first, let source = fingerprint(of: manual) else { return nil }
        return folder.appending(path: Bundle.main.bundleIdentifier ?? "ManualKit").appending(path: source).appendingPathExtension("brickindex")
    }

    /// Reads a saved index; nil when there is none, or when it belongs to another version of the app or another file.
    public static func load(for manual: URL) -> ManualIndex? {
        let source = fingerprint(of: manual)
        for file in [fileURL(for: manual), ownURL(for: manual)].compactMap({ $0 }) {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let index = try? PropertyListDecoder().decode(ManualIndex.self, from: data) else { continue }
            if index.version == currentVersion, index.source == source { return index }
        }
        return nil
    }

    public func save(for manual: URL) throws { try save(for: manual, orAt: Self.ownURL(for: manual)) }

    func save(for manual: URL, orAt other: URL?) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        do { try data.write(to: Self.fileURL(for: manual), options: .atomic) } catch {
            guard let other else { throw error }
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: other, options: .atomic)
        }
    }
}
#endif

extension ManualIndex {
    /// Cheap to compute and different for any other manual: length plus a sample of the contents.
    static func fingerprint(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for part in 0..<16 {
            try? handle.seek(toOffset: size / 16 * UInt64(part))
            for byte in (try? handle.read(upToCount: 4096)) ?? Data() { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        }
        return "\(size)-\(String(hash, radix: 16))"
    }
}
