import Foundation

/// What the app remembers between launches.
enum Settings {
    /// Scripted runs must not change what the user finds next time.
    private static let isTemporary = CommandLine.arguments.contains("-tour")
    private static var memory: [String: Any] = [:]

    static func value<T>(_ key: String) -> T? { (memory[key] ?? (isTemporary ? nil : UserDefaults.standard.object(forKey: key))) as? T }

    static func set(_ value: Any, for key: String) {
        if isTemporary { memory[key] = value } else { UserDefaults.standard.set(value, forKey: key) }
    }

    /// `-name value` from the command line.
    nonisolated static func argument(_ name: String) -> String? { UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[name].map { "\($0)" } }
}
