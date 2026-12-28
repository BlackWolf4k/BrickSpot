import Foundation
import ImageIO
import PieceFinder
import UniformTypeIdentifiers

/// What the user says about the search: that a light is right or wrong, that a piece was missed, or, by picking it up, that it was found.
nonisolated struct Report: Codable, Sendable {
    enum Kind: String, Codable {
        case right, wrong, missed, taken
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
    /// The pictures of that moment are called `<pictures>_live.jpg` and, if the flash was used, `<pictures>_flash.jpg`.
    var pictures: String?
    /// How the camera stood: distance in millimetres, and which way is up.
    let camera: [Float]?
}

/// Keeps the reports in the project, so that the search can be tried on them later: a line for each in `Reports/reports.jsonl`, next to the
/// pictures. Nothing leaves the Mac.
actor ReportBook {
    static let shared = ReportBook()

    /// Pictures of picked-up pieces are only kept up to this many, because there are over a thousand pieces to pick up.
    private static let pictureLimit = 200

    private let folder: URL?

    private init() {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        // Next to the part library, because that is where the project is. What a script makes up does not belong there: it names another folder,
        // or nothing is kept.
        folder = if let name = arguments["reports"] { URL(fileURLWithPath: "\(name)") } else if arguments["tour"] != nil { nil }
        else { zip(ProjectFolder.places("Reports"), ProjectFolder.places("Library")).first { FileManager.default.fileExists(atPath: $0.1.path) }?.0 }
    }

    /// `photos` are the pictures the search used, by the ending of their names.
    func add(_ report: Report, photos: [String: Photo] = [:]) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var report = report
        if let name = report.pictures {
            for (ending, photo) in photos {
                let file = folder.appending(path: "\(name)_\(ending).jpg")
                if !FileManager.default.fileExists(atPath: file.path), report.kind != .taken || pictureCount(in: folder) < Self.pictureLimit { Self.save(photo, to: file) }
            }
            if !FileManager.default.fileExists(atPath: folder.appending(path: "\(name)_live.jpg").path) { report.pictures = nil }
        }
        let coder = JSONEncoder()
        coder.dateEncodingStrategy = .iso8601
        coder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? coder.encode(report) else { return }
        line.append(0x0A)
        let list = folder.appending(path: "reports.jsonl")
        if let file = try? FileHandle(forWritingTo: list) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: line)
        } else { try? line.write(to: list) }
    }

    private func pictureCount(in folder: URL) -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count { $0.hasSuffix("_live.jpg") } }

    private static func save(_ photo: Photo, to file: URL) {
        guard let image = photo.image(), let out = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        CGImageDestinationFinalize(out)
    }
}
