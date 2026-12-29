import Depot
import SwiftUI

/// Where everything the app collects goes: a folder on another computer, such as a NAS, that `Config/storage.json` names. It goes there straight
/// from memory. Without that file, as on any other Mac, nothing is kept.
nonisolated enum Storage {
    /// Versions that are passed on have no storage; see `build-app.sh`.
    #if WITHOUT_STORAGE
    static let depot: Depot? = nil
    static let isThere = false
    #else
    static let depot: Depot? = {
        // What a script makes up does not belong there: it names a place of its own, or nothing is kept.
        if let own = Settings.argument("storage") { return Depot.Place(contentsOf: URL(fileURLWithPath: own)).map(Depot.init) }
        guard Settings.argument("tour") == nil else { return nil }
        return ProjectFolder.places("Config/storage.json").lazy.compactMap(Depot.Place.init).first.map(Depot.init)
    }()
    /// Whether the app asks how the search does. Without a place to keep the answers, it would ask for nothing. Only scripts try it out then, unless
    /// they say `-storage none`, to see what the app is like on another Mac.
    static var isThere: Bool { depot != nil || Settings.argument("tour") != nil && Settings.argument("storage") == nil }
    #endif

    /// A name that sorts by time.
    static func name(at time: Date) -> String {
        time.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }
}

#if os(macOS)
/// Lets nothing get lost when the app quits: it disappears at once, but only ends when everything it has collected is where it belongs.
final class Goodbye: NSObject, NSApplicationDelegate {
    /// Switches off whatever must not go on unseen, and returns what still has to be handed over.
    var onQuit: () -> Task<Void, Never>? = { nil }

    /// Nobody can see the app while it waits, so that must not take long. After half a minute, macOS tells the user that it goes on in the background,
    /// or ends it.
    private nonisolated static let patience = Duration.seconds(25)
    private var isOver = false

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let depot = Storage.depot else { return .terminateNow }
        let rest = onQuit()
        for window in app.windows { window.orderOut(nil) }
        // The main queue may be what the app is quitting from. Nothing below may need it, or both would wait for each other.
        Task.detached {
            await rest?.value
            // The other computer may have to wake up first.
            _ = await depot.finish(within: Self.patience)
            self.end(app)
        }
        // In case a camera does not let go.
        Task.detached {
            try? await Task.sleep(for: Self.patience)
            self.end(app)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { Depot.hangUp() }

    private nonisolated func end(_ app: NSApplication) {
        RunLoop.main.perform(inModes: [.common, .modalPanel]) {
            MainActor.assumeIsolated {
                if !self.isOver { app.reply(toApplicationShouldTerminate: true) }
                self.isOver = true
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
#endif
