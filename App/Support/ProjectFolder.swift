import BrickParts
import Foundation

/// What lies in the project next to the app: manuals, the part library, camera samples. An iPad has no such folder: there, the app brings the part
/// library along, and keeps the rest in the folder of its own that Files shows.
nonisolated enum ProjectFolder {
    #if os(macOS)
    /// A folder of the given name next to the app, and the one in the project the app was built from.
    static func places(_ name: String) -> [URL] {
        let project = Bundle.main.object(forInfoDictionaryKey: "ProjectFolder") as? String
        return [Bundle.main.bundleURL.deletingLastPathComponent().appending(path: name), project.map { URL(fileURLWithPath: $0).appending(path: name) }].compactMap { $0 }
    }

    /// A file that was open before.
    static func file(_ path: String) -> URL { URL(fileURLWithPath: path) }
    #else
    static func places(_ name: String) -> [URL] { [URL.documentsDirectory.appending(path: name), Bundle.main.bundleURL.appending(path: name)] }

    /// A file that was open before. The app's folder gets another path with every update.
    static func file(_ path: String) -> URL { places("Manuals")[0].appending(path: URL(fileURLWithPath: path).lastPathComponent) }

    /// Copies a manual into the app's folder, because other apps only lend it for a moment.
    @concurrent static func keep(_ manual: URL) async throws -> URL {
        let folder = places("Manuals")[0], own = folder.appending(path: manual.lastPathComponent), isLent = manual.startAccessingSecurityScopedResource()
        defer { if isLent { manual.stopAccessingSecurityScopedResource() } }
        guard manual.resolvingSymlinksInPath() != own.resolvingSymlinksInPath() else { return own }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // It may still have to come from iCloud, which the coordinator sees to.
        let fresh = URL.temporaryDirectory.appending(path: UUID().uuidString)
        var refusal: NSError?, copying = Result<Void, any Error>.success(())
        NSFileCoordinator().coordinate(readingItemAt: manual, options: .withoutChanges, error: &refusal) { there in copying = Result { try FileManager.default.copyItem(at: there, to: fresh) } }
        if let refusal { throw refusal }
        try copying.get()
        _ = try FileManager.default.replaceItemAt(own, withItemAt: fresh)
        // Some apps hand over a copy, which nobody else would clear away.
        if manual.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: manual) }
        return own
    }
    #endif

    /// Opens the shapes of all LEGO parts, which takes a moment; nil when the library is missing. It is large, so nobody should hold on to it.
    static func library() -> PartLibrary? { places("Library").lazy.compactMap { PartLibrary(folder: $0) }.first }
}
