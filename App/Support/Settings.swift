import Foundation

/// What the app remembers between launches. The Release forgets everything when it ends, except for the place in the manual.
enum Settings {
    private static var memory: [String: Any] = [:]

    #if RELEASE
    static func value<T>(_ key: String) -> T? { memory[key] as? T }

    static func set(_ value: Any, for key: String) { memory[key] = value }

    /// The file of the last manual, and the page that was open in it.
    struct Bookmark: Equatable { let path: String, page: Int }

    /// The only thing that outlives the Release, so that nobody has to look for either again.
    static var bookmark: Bookmark? = {
        guard let saved = store?.dictionary(forKey: bookmarkKey), let path = saved["manual"] as? String, let page = saved["page"] as? Int else { return nil }
        return Bookmark(path: path, page: page)
    }() {
        didSet { if let bookmark { store?.set(["manual": bookmark.path, "page": bookmark.page], forKey: bookmarkKey) } else { store?.removeObject(forKey: bookmarkKey) } }
    }

    private static let bookmarkKey = "Bookmark"
    #if DEBUG
    /// Scripted runs must not change what the user finds next time. They keep theirs in the file that `-settings` names, or nowhere.
    private static let store = CommandLine.arguments.contains("-tour") ? argument("settings").flatMap { UserDefaults(suiteName: $0) } : .standard
    #else
    private static let store: UserDefaults? = .standard
    #endif
    #else
    /// Scripted runs must not change what the user finds next time.
    private static let isTemporary = CommandLine.arguments.contains("-tour")

    static func value<T>(_ key: String) -> T? { (memory[key] ?? (isTemporary ? nil : UserDefaults.standard.object(forKey: key))) as? T }

    static func set(_ value: Any, for key: String) {
        if isTemporary { memory[key] = value } else { UserDefaults.standard.set(value, forKey: key) }
    }
    #endif

    /// `-name value` from the command line.
    nonisolated static func argument(_ name: String) -> String? { UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[name].map { "\($0)" } }
}
