#if os(macOS) && !RELEASE
import Depot
import Foundation
import ImageIO
import PieceFinder
import UniformTypeIdentifiers

/// What the user says about the search: that a light is right or wrong, that a piece was missed, or, by taking it away, that it was found.
nonisolated struct Report: Codable, Sendable {
    enum Kind: String, Codable {
        case right, wrong, missed, taken
        /// It was picked up, but then it lay on the table again. That says nothing about the light.
        case moved
        /// The report before it, about the same place, was a slip.
        case withdrawn
    }

    var kind: Kind
    var time = Date.now
    /// The piece that was looked for, and the step it was for.
    let element: String, name: String, step: Int?
    /// Where, in pixels of the pictures.
    let x: Int, y: Int
    /// Whether the search was sure of a light; nothing if it had not lit up the place itself.
    var wasSure: Bool?
    /// Whether the piece had been clicked in the manual. Otherwise the pointer just rested on it, and it may have been taken for another reason.
    var wasPicked: Bool?
    /// The pictures of that moment are called `<pictures>_live.jpg` and, if the flash was used, `<pictures>_flash.jpg`.
    var pictures: String?
    /// What happened before and after it, among the recordings.
    var clip: String?
    /// How the camera stood: distance in millimetres, and which way is up.
    let camera: [Float]?
}

/// Keeps the reports together with the pictures of that moment, so that the search can be tried on them later: a line for each in `reports.jsonl`.
/// They only go to the user's own computers; see `Storage`.
actor ReportBook {
    static let shared = ReportBook()

    /// Pictures that are there or on their way.
    private var sent: Set<String> = []

    /// `photos` are the pictures the search used, by the ending of their names.
    func add(_ report: Report, photos: [String: Photo] = [:]) async {
        guard let depot = Storage.depot else { return }
        if let name = report.pictures {
            for (ending, photo) in photos {
                let file = "\(name)_\(ending).jpg"
                if sent.insert(file).inserted, let data = photo.jpeg { await depot.keep(data, as: file, on: .reports) }
            }
        }
        let coder = JSONEncoder()
        coder.dateEncodingStrategy = .iso8601
        coder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? coder.encode(report) else { return }
        line.append(0x0A)
        await depot.keep(line, as: "reports.jsonl", on: .reports, isMore: true)
    }
}

extension ReportBook {
    /// Keeps a table that the user has checked: its pictures, one with the marks on it for people to look at, and what is where. If the same table
    /// is saved once more, that takes the place of the first.
    func keep(_ table: CheckedTable, as name: String, photos: [String: Photo]) async {
        guard let depot = Storage.depot, let marks = table.data else { return }
        for (ending, photo) in photos { if let data = photo.jpeg { await depot.keep(data, as: "\(name)_\(ending).jpg", on: .gold) } }
        if let data = photos["live"].flatMap(table.drawn)?.jpeg { await depot.keep(data, as: "\(name)_marked.jpg", on: .gold) }
        // This comes last, because it is worth nothing without its pictures.
        await depot.keep(marks, as: "\(name).json", on: .gold)
    }
}

extension Photo {
    /// As a file, in memory.
    nonisolated var jpeg: Data? { image()?.jpeg }
}

extension CGImage {
    nonisolated fileprivate var jpeg: Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, self, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
#endif
