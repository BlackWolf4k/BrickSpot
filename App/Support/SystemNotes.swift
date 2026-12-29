#if os(macOS) && RELEASE
import Foundation

/// What macOS writes into an app's settings by itself, such as the last folder whenever somebody chooses a file. All of that begins with "NS". The
/// Release saves nothing, so it does not leave this behind either.
struct SystemNotes {
    private let app: String, file: URL
    private let before: [String: Any]
    private let wasThere: Bool

    /// To be made before macOS writes anything.
    init(app: String = Bundle.main.bundleIdentifier ?? "", file: URL? = nil) {
        self.app = app
        self.file = file ?? .libraryDirectory.appending(path: "Preferences/\(app).plist")
        before = Self.settings(of: app)
        wasThere = FileManager.default.fileExists(atPath: self.file.path)
    }

    /// Puts everything back to what it was. The Debug version has its settings in the same place, and those are left alone.
    func undo() {
        let now = Self.settings(of: app)
        for key in Set(before.keys).union(now.keys) where key.hasPrefix("NS") && !Self.isSame(before[key], now[key]) { CFPreferencesSetAppValue(key as CFString, before[key] as CFPropertyList?, app as CFString) }
        CFPreferencesAppSynchronize(app as CFString)
        // Without anything in it, macOS would leave an empty file.
        if !wasThere, Self.settings(of: app).isEmpty { try? FileManager.default.removeItem(at: file) }
    }

    private static func settings(of app: String) -> [String: Any] {
        CFPreferencesCopyMultiple(nil, app as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] ?? [:]
    }

    private static func isSame(_ a: Any?, _ b: Any?) -> Bool { a == nil ? b == nil : (a as? NSObject)?.isEqual(b) ?? false }
}
#endif
