import BrickParts
import Foundation

/// What may lie in the project next to the app: manuals, camera samples, the place of the storage. The app runs without all of it, on any Mac, and the
/// Release does not even look for it. An iPad has no such folder: there, the app keeps these things in the folder of its own that Files shows.
nonisolated enum ProjectFolder {
    #if os(macOS)
    /// Whatever has this name next to the app. What is certainly not there is left out: the app may lie in a folder that macOS guards, such as
    /// Downloads, and nobody should be asked about that for nothing.
    static func places(_ name: String) -> [URL] {
        #if RELEASE && !DEBUG
        return []
        #else
        var folders = [Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL]
        #if DEBUG
        // Xcode builds into a folder far away from the project.
        let project = URL(filePath: #filePath).appending(path: "../../..").standardizedFileURL
        if project.path != folders[0].path { folders.append(project) }
        #endif
        return folders.map { $0.appending(path: name) }.filter { place in
            do { return try place.checkResourceIsReachable() } catch { return (error as? CocoaError)?.code != .fileReadNoSuchFile }
        }
        #endif
    }

    /// A file that was open before.
    static func file(_ path: String) -> URL { URL(fileURLWithPath: path) }
    #else
    static func places(_ name: String) -> [URL] { [URL.documentsDirectory.appending(path: name)] }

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

    /// Opens the shapes of all LEGO parts, which the app brings along. That takes a moment. They are many, so nobody should hold on to them.
    static func library() -> PartLibrary? { Bundle.main.resourceURL.flatMap { PartLibrary(folder: $0.appending(path: "Library")) } }
}
