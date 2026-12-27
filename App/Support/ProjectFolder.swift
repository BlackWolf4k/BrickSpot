import BrickParts
import Foundation

/// What lies in the project next to the app: manuals, the part library, camera samples.
nonisolated enum ProjectFolder {
    /// A folder of the given name next to the app, and the one in the project the app was built from.
    static func places(_ name: String) -> [URL] {
        let project = Bundle.main.object(forInfoDictionaryKey: "ProjectFolder") as? String
        return [Bundle.main.bundleURL.deletingLastPathComponent().appending(path: name), project.map { URL(fileURLWithPath: $0).appending(path: name) }].compactMap { $0 }
    }

    /// Opens the shapes of all LEGO parts, which takes a moment; nil when the library is missing. It is large, so nobody should hold on to it.
    static func library() -> PartLibrary? { places("Library").lazy.compactMap { PartLibrary(folder: $0) }.first }
}
