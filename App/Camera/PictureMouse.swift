#if os(macOS)
import SwiftUI

/// What the mouse does on the live picture: its wheel zooms where the pointer is, and with the right button held down, the picture moves along. In
/// the version that collects, there are also double-clicks and a menu for a click with the right button.
struct PictureMouse: NSViewRepresentable {
    @Binding var zoom: Zoom
    #if !RELEASE
    struct Item {
        let title: String, symbol: String
        let action: () -> Void
    }

    var onDoubleClick: (CGPoint) -> Void = { _ in }
    /// What the menu offers at a place; nothing where there is nothing to say.
    var menu: (CGPoint) -> [Item] = { _ in [] }
    #endif

    func makeNSView(context: Context) -> MouseView { MouseView() }

    func updateNSView(_ view: MouseView, context: Context) {
        view.change = { edit in edit(&zoom) }
        view.isZoomed = zoom.isOn
        #if !RELEASE
        view.onDoubleClick = onDoubleClick
        view.items = menu
        #endif
    }
}

final class MouseView: NSView {
    var change: ((inout Zoom) -> Void) -> Void = { _ in }
    var isZoomed = false
    /// Where the right button went down, and where the pointer was last since it moves the picture.
    private var pressed: CGPoint?, dragged: CGPoint?
    #if !RELEASE
    var onDoubleClick: (CGPoint) -> Void = { _ in }
    var items: (CGPoint) -> [PictureMouse.Item] = { _ in [] }
    #endif

    override var isFlipped: Bool { true }
    /// Whoever looks at the table may have another window in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    // MARK: Zooming

    func enlarge(by k: CGFloat, at p: CGPoint) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        change { $0.enlarge(by: k, at: CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)) }
    }

    override func scrollWheel(with event: NSEvent) {
        // What a trackpad adds after the fingers have left it would go too far.
        guard event.momentumPhase.isEmpty else { return }
        // Away from the hand is closer to the bricks, whichever way pages scroll.
        let way = event.scrollingDeltaY * (event.isDirectionInvertedFromDevice ? -1 : 1)
        guard way != 0 else { return }
        // A trackpad tells how far the fingers went, a wheel counts its notches. When it turns slowly, it calls each of them only a tenth of one.
        let turn = event.hasPreciseScrollingDeltas ? way * 0.008 : (way > 0 ? max(1, way) : min(-1, way)) * 0.16
        enlarge(by: exp(max(-0.6, min(0.6, turn))), at: point(event))
    }

    override func magnify(with event: NSEvent) { enlarge(by: 1 + event.magnification, at: point(event)) }
    override func smartMagnify(with event: NSEvent) { enlarge(by: isZoomed ? 0 : 2.5, at: point(event)) }

    // MARK: Moving

    override func rightMouseDown(with event: NSEvent) { pressed = point(event) }

    override func rightMouseDragged(with event: NSEvent) {
        let p = point(event)
        guard let pressed, isZoomed, bounds.width > 0, bounds.height > 0 else { return }
        if dragged == nil {
            // A click may shake a little.
            guard hypot(p.x - pressed.x, p.y - pressed.y) > 3 else { return }
            NSCursor.closedHand.push()
        }
        let last = dragged ?? pressed
        dragged = p
        change { $0.move(by: CGSize(width: (p.x - last.x) / bounds.width, height: (p.y - last.y) / bounds.height)) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if dragged != nil { NSCursor.pop() }
        #if !RELEASE
        if dragged == nil, let pressed, let menu = menu(at: pressed) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
        #endif
        pressed = nil
        dragged = nil
    }

    #if !RELEASE
    // MARK: Reporting

    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onDoubleClick(point(event)) } }

    /// For a click with the control key.
    override func menu(for event: NSEvent) -> NSMenu? { menu(at: point(event)) }

    func menu(at p: CGPoint) -> NSMenu? {
        let items = items(p)
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        for i in items {
            let entry = NSMenuItem(title: i.title, action: #selector(pick), keyEquivalent: "")
            entry.target = self
            entry.representedObject = i
            entry.image = NSImage(systemSymbolName: i.symbol, accessibilityDescription: nil)
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func pick(_ entry: NSMenuItem) { (entry.representedObject as? PictureMouse.Item)?.action() }
    #endif
}
#endif
