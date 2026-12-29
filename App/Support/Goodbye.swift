#if os(macOS) && RELEASE
import AppKit

/// Ends the app as soon as its window is closed, whatever else is open or going on. Nothing of it stays, neither in the background nor on the disk.
final class Goodbye: NSObject, NSApplicationDelegate {
    /// Switches off the camera and the search.
    var onQuit: () -> Void = {}
    private let notes = SystemNotes()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The settings and "About BrickSpot" are windows as well, and would keep the app going.
        NotificationCenter.default.addObserver(self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func windowCloses(_ notification: Notification) {
        if (notification.object as? NSWindow)?.identifier?.rawValue.hasPrefix(BrickSpotApp.window) == true { NSApp.terminate(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // In case a camera does not let go.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) { _exit(0) }
        onQuit()
        notes.undo()
    }
}
#endif
