#if os(macOS)
import AppKit
import ManualKit
import SwiftUI

extension PageView: NSViewRepresentable {
    func makeNSView(context: Context) -> PageCanvas { MouseCanvas(reader: reader, onPick: pick, onPoint: point) }
    func updateNSView(_ canvas: PageCanvas, context: Context) { update(canvas) }
}

/// The page on a Mac, with a mouse or a trackpad, and the keyboard.
final class MouseCanvas: PageCanvas, NSPopoverDelegate {
    private var pressed: CGPoint?
    private var isDragging = false
    private var swiped: CGFloat = 0
    private var hasSwiped = false
    private var lastWheelTurn = Date.distantPast
    /// The question which part a piece is, for as long as it is open.
    private var chooser: NSPopover?

    override func makeGround() -> CALayer {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer!.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        return layer!
    }

    override var pixels: CGFloat { window?.backingScaleFactor ?? 2 }
    override var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    override func describe(_ text: String) { setAccessibilityLabel(text) }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.isMovableByWindowBackground = false
        sharpen()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sharpen()
    }

    override func layout() {
        super.layout()
        place()
        sharpen(after: 0.12)
    }

    // MARK: Zoom and pages

    override func magnify(with event: NSEvent) { zoom(to: zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil)) }

    override func smartMagnify(with event: NSEvent) { zoom(to: zoom > 1 ? 1 : 2.5, around: convert(event.locationInWindow, from: nil), animated: true) }

    override func scrollWheel(with event: NSEvent) {
        if zoom > 1 {
            move(by: CGSize(width: event.scrollingDeltaX, height: -event.scrollingDeltaY))
            track(convert(event.locationInWindow, from: nil))
            return
        }
        if event.hasPreciseScrollingDeltas {
            // One page per swipe, however long it is.
            if event.phase == .began { swiped = 0; hasSwiped = false }
            guard event.momentumPhase.isEmpty, !hasSwiped else { return }
            swiped += event.scrollingDeltaX
            if abs(swiped) > 45 { hasSwiped = true; reader.turn(by: swiped < 0 ? 1 : -1) }
        } else {
            let delta = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
            guard delta != 0, Date.now.timeIntervalSince(lastWheelTurn) > 0.18 else { return }
            lastWheelTurn = .now
            reader.turn(by: delta < 0 ? 1 : -1)
        }
    }

    override func swipe(with event: NSEvent) { if event.deltaX != 0 { reader.turn(by: event.deltaX < 0 ? 1 : -1) } }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .rightArrow, .downArrow, .pageDown: reader.turn(by: 1)
        case .leftArrow, .upArrow, .pageUp: reader.turn(by: -1)
        case .home: reader.show(page: 1)
        case .end: reader.show(page: reader.pages.pageCount)
        default:
            switch event.charactersIgnoringModifiers {
            case " ": reader.turn(by: event.modifierFlags.contains(.shift) ? -1 : 1)
            case "\u{1B}" where isAsking: closeQuestion()
            case "\u{1B}" where kept != nil: onPick(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: Pointer

    override var mouse: CGPoint {
        #if DEBUG
        if let feigned { return feigned }
        #endif
        return window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? super.mouse
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) {
        if !isAsking { clearHit() }
        reader.turningSide = nil
        reader.isNearBottom = false
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with event: NSEvent) { setCursor() }

    override func setCursor() {
        if isDragging { NSCursor.closedHand.set() } else if hit != nil || reader.turningSide != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isSpent(event) else { return }
        pressed = convert(event.locationInWindow, from: nil)
        isDragging = false
        isParked = false
        track(pressed!)
    }

    /// Whether a click has done all it should by closing the question which part a piece is. The second half of a double-click still belongs to it.
    private func isSpent(_ press: NSEvent) -> Bool {
        let p = convert(press.locationInWindow, from: nil), since = press.timestamp - closing.time
        if !isAsking, since > 0, since > NSEvent.doubleClickInterval || hypot(p.x - closing.place.x, p.y - closing.place.y) > 5 { return false }
        closeQuestion()
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !isDragging, hypot(p.x - start.x, p.y - start.y) < 4 { return }
        isDragging = true
        guard zoom > 1 else { return }
        clearHit()
        move(by: CGSize(width: event.deltaX, height: -event.deltaY))
        setCursor()
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; isDragging = false; setCursor() }
        guard pressed != nil, !isDragging else { return }
        if let hit { if event.modifierFlags.contains(.control) { ask(about: hit) } else { pick(hit) } }
        else if let side = reader.turningSide { reader.turn(by: side == .right ? 1 : -1) }
        else if kept != nil { onPick(nil) }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !isSpent(event) else { return }
        isParked = false
        track(convert(event.locationInWindow, from: nil))
        if let hit { ask(about: hit) }
    }

    // MARK: The question which part a piece is

    override var isAsking: Bool { chooser != nil }

    override func open(_ question: ChooserView, at piece: CGRect) {
        let popover = NSPopover(), content = NSHostingController(rootView: question)
        // A click outside closes it.
        popover.behavior = .transient
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.delegate = self
        popover.show(relativeTo: piece, of: self, preferredEdge: .maxY)
        chooser = popover
    }

    override func closeQuestion() { chooser?.close() }

    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === chooser else { return }
        chooser = nil
        endQuestion()
    }

    #if DEBUG
    /// What the question looks like.
    var question: NSView? { chooser?.contentViewController?.view }
    #endif
}
#endif
