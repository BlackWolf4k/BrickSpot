import Compression
import Foundation
@testable import BrickParts

/// Packs data the way zip and gzip do, so that the tests need no files from elsewhere.
enum Packing {
    static func deflated(_ data: Data) -> Data {
        var out = Data(count: data.count + 200)
        let room = out.count
        let n = out.withUnsafeMutableBytes { o in data.withUnsafeBytes { i in
            compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, room, i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
        } }
        return out.prefix(n)
    }

    /// Little-endian numbers, each with the count of its bytes.
    private static func numbers(_ list: (value: Int, count: Int)...) -> Data { Data(list.flatMap { n in (0..<n.count).map { UInt8(n.value >> (8 * $0) & 255) } }) }

    static func zip(_ files: [(name: String, content: String, isDeflated: Bool)], comment: String = "") -> Data {
        var out = Data(), table = Data()
        for f in files {
            let plain = Data(f.content.utf8), packed = f.isDeflated ? deflated(plain) : plain, name = Data(f.name.utf8), start = out.count, extra = Data([1, 2, 3])
            // Method, time and date, checksum (nobody looks at it), sizes, length of the name and of the extra field.
            let common = numbers((f.isDeflated ? 8 : 0, 2), (0, 4), (0, 4), (packed.count, 4), (plain.count, 4), (name.count, 2), (extra.count, 2))
            for part in [numbers((0x0403_4b50, 4), (20, 2), (0, 2)), common, name, extra, packed] { out += part }
            for part in [numbers((0x0201_4b50, 4), (20, 2), (20, 2), (0, 2)), common, numbers((0, 6), (0, 4), (start, 4)), name, extra] { table += part }
        }
        let end = numbers((0x0605_4b50, 4), (0, 4), (files.count, 2), (files.count, 2), (table.count, 4), (out.count, 4), (comment.utf8.count, 2))
        return out + table + end + Data(comment.utf8)
    }

    static func gzip(_ content: String, name: String? = nil) -> Data {
        let plain = Data(content.utf8), title = name.map { Data($0.utf8) + Data([0]) } ?? Data()
        return Data([0x1f, 0x8b, 8, name == nil ? 0 : 8, 0, 0, 0, 0, 0, 3]) + title + deflated(plain) + numbers((0, 4), (plain.count, 4))
    }
}

/// A library with a handful of made-up parts, written to a folder of its own.
struct ToyLibrary {
    let folder = FileManager.default.temporaryDirectory.appending(path: "BrickPartsTests-\(UUID().uuidString)")

    static let config = """
    0 LDraw.org Configuration File
    0 !COLOUR Black                 CODE   0   VALUE #1B2A34   EDGE #808080
    0 !COLOUR Dark_Bluish_Grey      CODE  72   VALUE #646464   EDGE #333333
    0 !COLOUR Trans_Orange          CODE  57   VALUE #F08F1C   EDGE #A45C28   ALPHA 128
    """
    /// Five sides of a box from -1 to 1, open below, as LDraw counts: y points down.
    static let box = """
    0 Box
    4 16 -1 0 -1 1 0 -1 1 0 1 -1 0 1
    4 16 -1 0 -1 1 0 -1 1 1 -1 -1 1 -1
    4 16 -1 0 1 1 0 1 1 1 1 -1 1 1
    4 16 -1 0 -1 -1 0 1 -1 1 1 -1 1 -1
    4 16 1 0 -1 1 0 1 1 1 1 1 1 -1
    2 24 -1 0 -1 1 0 -1
    """
    static let stud = """
    0 Stud
    3 16 -6 -4 -6 6 -4 -6 0 -4 6
    2 24 -6 -4 -6 6 -4 -6
    """
    /// Half a stud by half a stud and one plate high, hollow with a 1.6 mm ceiling, one stud on top and a stripe in another colour.
    static let plate = """
    0 Plate  1 x  1 with Stripe\r
    1 16 0 0 0 10 0 0 0 8 0 0 0 10 box.dat\r
    4 16 -6 4 -6 6 4 -6 6 4 6 -6 4 6\r
    1 16 0 0 0 1 0 0 0 1 0 0 0 1 stud.dat\r
    1 4 0 8 0 2 0 0 0 1 0 0 0 2 box.dat\r
    """

    init() throws {
        for f in ["LDraw", "Rebrickable"] { try FileManager.default.createDirectory(at: folder.appending(path: f), withIntermediateDirectories: true) }
        let files: [(String, String, Bool)] = [("ldraw/LDConfig.ldr", Self.config, true), ("ldraw/p/box.dat", Self.box, true), ("ldraw/p/Stud.dat", Self.stud, false), ("ldraw/parts/3024.dat", Self.plate, true),
                                               ("ldraw/parts/30008.dat", "0 ~Moved to 3024\n1 16 0 0 0 1 0 0 0 1 0 0 0 1 3024.dat", true)]
        try Packing.zip(files.map { (name: $0.0, content: $0.1, isDeflated: $0.2) }).write(to: folder.appending(path: "LDraw/complete.zip"))
        let rows = "element_id,part_num,color_id,design_id\r\n302421,3024,72,3024\r\n302422,3024pr0007,0,99999\r\n302423,99998,57,30008\r\n302424,77777,0,77777\r\n302425,3024,182,\r\n"
        try Packing.gzip(rows, name: "elements.csv").write(to: folder.appending(path: "Rebrickable/elements.csv.gz"))
    }

    /// The folder was made by this test, so it goes with it.
    func remove() { try? FileManager.default.removeItem(at: folder) }
}
