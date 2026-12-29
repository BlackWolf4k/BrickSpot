import SwiftUI

#if os(macOS)
typealias PlatformView = NSView
#else
typealias PlatformView = UIView
#endif

/// What the Mac and the iPad call by different names, and what only newer systems have.
extension View {
    /// Liquid Glass, or a frosted surface where the system does not know it.
    @ViewBuilder func glass(in shape: some Shape) -> some View {
        if #available(macOS 26, iOS 26, *) { glassEffect(.regular, in: shape) } else { background(.regularMaterial, in: shape) }
    }

    /// Makes a button of the same material. A prominent one has the colour of the app.
    @ViewBuilder func glassButton(isProminent: Bool = false) -> some View {
        if #available(macOS 26, iOS 26, *) {
            if isProminent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if isProminent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// Makes a button look like a link.
    func linkButton() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(LinkLook())
        #endif
    }

    /// Lets a small symbol be hit from a little further away where fingers do it.
    func roomForFingers() -> some View {
        #if os(macOS)
        self
        #else
        padding(12).contentShape(.rect).padding(-12)
        #endif
    }
}

#if os(iOS)
private struct LinkLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.tint).opacity(configuration.isPressed ? 0.4 : 1).roomForFingers()
    }
}
#endif

/// The app itself, as the two systems see it.
enum ThisApp {
    #if os(macOS)
    static let device = "Mac"
    static let comesForward = NSApplication.didBecomeActiveNotification
    /// Whether anybody can see its window.
    static var isInView: Bool { NSApp.occlusionState.contains(.visible) }
    /// Whether the system takes the camera away while nobody can see the app.
    static let losesCamera = false
    static let canBeHeldUpright = false
    /// Whether there is a frame above the app that keeps the buttons away from the edge of the screen.
    static let hasWindowFrame = true
    #else
    static let device = "iPad"
    static let comesForward = UIApplication.didBecomeActiveNotification
    static var isInView: Bool { UIApplication.shared.applicationState != .background }
    static let losesCamera = true
    static let canBeHeldUpright = true
    static let hasWindowFrame = false
    #endif
}

/// How the app talks about what people do with it, by mouse or with their fingers.
struct Wording {
    let click: String, point: String
    /// What opens the menu of a light.
    let menu: String

    static let mouse = Wording(click: "Click", point: "Point at", menu: "right-click"), fingers = Wording(click: "Tap", point: "Tap", menu: "hold")
    #if os(macOS)
    static let here = mouse
    #else
    static let here = fingers
    #endif

    /// What to do while no piece is lit up.
    func invitation(isReady: Bool) -> String { isReady ? "\(point) a piece in the manual, and it lights up here." : "The pieces light up here as soon as the manual is read." }
}
