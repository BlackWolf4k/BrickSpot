import AppKit
import Depot
import Foundation

/// Where everything the app collects goes: a folder on another computer, such as a NAS, that `Config/storage.json` names. It goes there straight
/// from memory. Without that file, nothing is kept.
nonisolated enum Storage {
    static let depot: Depot? = {
        // What a script makes up does not belong there: it names a place of its own, or nothing is kept.
        if let own = Settings.argument("storage") { return Depot.Place(contentsOf: URL(fileURLWithPath: own)).map(Depot.init) }
        guard Settings.argument("tour") == nil else { return nil }
        return ProjectFolder.places("Config/storage.json").lazy.compactMap(Depot.Place.init).first.map(Depot.init)
    }()

    /// A name that sorts by time.
    static func name(at time: Date) -> String {
        time.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }
}

/// Lets nothing get lost when the app quits: it disappears at once, but only ends when everything it has collected is where it belongs.
final class Goodbye: NSObject, NSApplicationDelegate {
    /// Switches off whatever must not go on unseen.
    var onQuit: () -> Void = {}

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let depot = Storage.depot else { return .terminateNow }
        onQuit()
        for window in app.windows { window.orderOut(nil) }
        Task.detached {
            // The other computer may have to wake up first.
            _ = await depot.finish(within: .seconds(60))
            // The main queue may be what the app is quitting from, and would wait for itself.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated { app.reply(toApplicationShouldTerminate: true) } }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }
}
