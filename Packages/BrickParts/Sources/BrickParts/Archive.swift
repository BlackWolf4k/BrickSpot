import Compression
import Foundation

/// Reads single files out of a zip archive without unpacking the rest.
public final class Archive: Sendable {
    private struct Entry { let offset: Int, packed: Int, size: Int, isDeflated: Bool }

    private let data: Data
    private let entries: [String: Entry]

    public init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 22 else { return nil }
        self.data = data
        // The table of contents is found from the end of the file.
        var end = data.count - 22
        while end >= max(0, data.count - 66_000), data.number(end, 4) != 0x0605_4b50 { end -= 1 }
        guard end >= 0, data.number(end, 4) == 0x0605_4b50 else { return nil }
        var at = data.number(end + 16, 4), found: [String: Entry] = [:]
        for _ in 0..<data.number(end + 10, 2) {
            guard at + 46 <= data.count, data.number(at, 4) == 0x0201_4b50 else { return nil }
            let name = data.number(at + 28, 2), extra = data.number(at + 30, 2), comment = data.number(at + 32, 2)
            guard at + 46 + name <= data.count else { return nil }
            found[String(decoding: data[(at + 46)..<(at + 46 + name)], as: UTF8.self).lowercased()] = Entry(offset: data.number(at + 42, 4), packed: data.number(at + 20, 4), size: data.number(at + 24, 4), isDeflated: data.number(at + 10, 2) == 8)
            at += 46 + name + extra + comment
        }
        entries = found
    }

    public func contains(_ name: String) -> Bool { entries[name.lowercased()] != nil }

    public func read(_ name: String) -> Data? {
        guard let e = entries[name.lowercased()], e.offset + 30 <= data.count, data.number(e.offset, 4) == 0x0403_4b50 else { return nil }
        let start = e.offset + 30 + data.number(e.offset + 26, 2) + data.number(e.offset + 28, 2)
        guard start + e.packed <= data.count else { return nil }
        return e.isDeflated ? data[start..<(start + e.packed)].inflated(to: e.size) : data[start..<(start + e.packed)]
    }
}

extension Data {
    /// A little-endian number.
    fileprivate func number(_ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(self[startIndex + at + $1]) << (8 * $1) } }

    fileprivate func inflated(to size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { o in withUnsafeBytes { i in
            compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size, i.bindMemory(to: UInt8.self).baseAddress!, count, nil, COMPRESSION_ZLIB)
        } }
        return n == size ? out : nil
    }

    /// The content of a .gz file.
    public var gunzipped: Data? {
        guard count > 18, self[startIndex] == 0x1f, self[startIndex + 1] == 0x8b else { return nil }
        let flags = self[startIndex + 3]
        var at = 10
        if flags & 4 != 0 { at += 2 + number(at, 2) }
        for bit in [UInt8(8), 16] where flags & bit != 0 { while at < count, self[startIndex + at] != 0 { at += 1 }; at += 1 }
        if flags & 2 != 0 { at += 2 }
        guard at < count - 8 else { return nil }
        return self[(startIndex + at)..<(endIndex - 8)].inflated(to: number(count - 4, 4))
    }
}
