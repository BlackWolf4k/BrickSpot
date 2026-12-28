import AppKit
import ManualKit
import SwiftUI

/// One page of the manual, as large as its side of the window allows, with the piece under the pointer lit up.
struct PageView: NSViewRepresentable {
    let reader: Reader
    /// The piece the camera is looking for, which stays lit.
    let picked: PiecePointer.Hit?
    /// A piece was picked, or put away again.
    let pick: (PieceTarget?) -> Void
    /// The pointer has come to rest on a piece, or has left it.
    let point: (PiecePointer.Hit?) -> Void

    func makeNSView(context: Context) -> PageCanvas { PageCanvas(reader: reader, onPick: pick, onPoint: point) }

    func updateNSView(_ canvas: PageCanvas, context: Context) {
        canvas.show(page: reader.page)
        canvas.keepLit(picked)
        canvas.obey(reader.zoomRequest)
        canvas.settle(reader.doubt)
    }
}

final class PageCanvas: NSView {
    private let reader: Reader
    private let onPick: (PieceTarget?) -> Void
    private let onPoint: (PiecePointer.Hit?) -> Void

    /// Everything that moves and zooms together, laid out in page points.
    private let sheet = CALayer()
    private let print = CALayer()
    private let mark = PieceMark(fill: 0.42)
    /// Stays on the piece the camera is looking for.
    private let keeper = PieceMark(fill: 0.3)
    /// The page that is being turned.
    private var turning: (layer: CALayer, landing: CGImage)?

    private var shown = 0
    private var zoom: CGFloat = 1
    /// The point of the page in the middle of the view.
    private var focus = CGPoint.zero
    private var hit: PiecePointer.Hit?
    private var kept: PiecePointer.Hit?
    private var pressed: CGPoint?
    private var isDragging = false
    private var swiped: CGFloat = 0
    private var hasSwiped = false
    private var lastWheelTurn = Date.distantPast
    private var obeyed = Reader.ZoomRequest()
    private var settled = Reader.Doubt()
    private var tagging: Task<Void, Never>?
    private var pointing: Task<Void, Never>?
    private var sharpening: Task<Void, Never>?
    /// The question which part a piece is, for as long as it is open.
    private var chooser: NSPopover?
    /// Where the pointer was when the last question was closed, and when that was, in the time of events.
    private var closing = (place: CGPoint.zero, time: TimeInterval.zero)
    /// The question was answered, and the pointer still is where the answer was. Nobody has pointed at what lies underneath.
    private var isParked = false
    #if DEBUG
    /// Where the pointer is said to be while a script drives the app.
    var feigned: CGPoint?
    #endif

    private var size: CGSize { reader.pages.pageSize }

    init(reader: Reader, onPick: @escaping (PieceTarget?) -> Void, onPoint: @escaping (PiecePointer.Hit?) -> Void) {
        self.reader = reader
        self.onPick = onPick
        self.onPoint = onPoint
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true

        sheet.anchorPoint = .zero
        sheet.bounds = CGRect(origin: .zero, size: size)
        // Gives turning pages depth.
        sheet.sublayerTransform.m34 = -1 / (size.width * 5)
        print.frame = sheet.bounds
        print.contentsGravity = .resize
        print.minificationFilter = .trilinear
        for l in [print, keeper.layer, mark.layer] { sheet.addSublayer(l) }
        layer?.addSublayer(sheet)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        reader.pages.paintThumbnails(around: reader.page)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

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

    // MARK: Geometry

    private var pixels: CGFloat { window?.backingScaleFactor ?? 2 }

    /// View points per page point. A whole number of pixels per page keeps lines crisp.
    private var scale: CGFloat {
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        return max(1, (size.width * fit * zoom * pixels).rounded(.down)) / (size.width * pixels)
    }

    /// Applies zoom and position, keeping the page inside the view.
    private func place(animated: Bool = false) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let k = scale, room = CGSize(width: bounds.width / k, height: bounds.height / k)
        func settle(_ v: CGFloat, _ length: CGFloat, _ room: CGFloat) -> CGFloat { room >= length - 0.5 ? length / 2 : min(max(v, room / 2), length - room / 2) }
        focus = CGPoint(x: settle(focus.x, size.width, room.width), y: settle(focus.y, size.height, room.height))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.22)
        sheet.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        sheet.position = CGPoint(x: ((bounds.midX - focus.x * k) * pixels).rounded() / pixels, y: ((bounds.midY - focus.y * k) * pixels).rounded() / pixels)
        mark.scale = k
        keeper.scale = k
        CATransaction.commit()
    }

    private func sheetPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - sheet.position.x) / scale, y: (p.y - sheet.position.y) / scale) }

    /// Position on the page in the PDF's own coordinates; nothing beside it.
    private func pagePoint(_ p: CGPoint) -> CGPoint? {
        let s = sheetPoint(p), box = reader.pages.box(of: shown)
        return CGRect(origin: .zero, size: size).contains(s) ? CGPoint(x: s.x + box.minX, y: s.y + box.minY) : nil
    }

    // MARK: Pages

    func show(page number: Int) {
        guard number != shown else { return }
        chooser?.close()
        land()
        let old = shown
        shown = number
        clearHit()
        keepLit(nil)
        setAccessibilityLabel("Manual, \(reader.title(ofPage: number))")

        if old > 0, abs(number - old) == 1, zoom == 1, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let next = best(number)?.image, print.contents != nil {
            turn(forward: number > old, to: next)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            print.contents = best(number)?.image
            CATransaction.commit()
        }
        place()
        paintBackdrop()
        sharpen()
    }

    private var pixelWidth: Int { min(3600, Int((size.width * scale * pixels).rounded())) }

    /// The sharpest version of a page that needs no waiting.
    private func best(_ number: Int) -> PageStore.Painted? { reader.pages.ready(number, width: pixelWidth) ?? reader.pages.thumbnail(number) }

    /// Paints the open page at screen resolution, then the ones next to it, so that turning a page never waits.
    private func sharpen(after delay: Double = 0) {
        sharpening?.cancel()
        guard shown > 0, bounds.width > 0 else { return }
        sharpening = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            let width = pixelWidth, number = shown, pages = reader.pages, painted = await pages.paint(number, width: width)
            guard !Task.isCancelled, number == shown else { return }
            if turning == nil, let painted {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                print.contents = painted.image
                CATransaction.commit()
            }
            paintBackdrop()
            guard zoom == 1 else { return }
            for n in [number + 1, number - 1] where n >= 1 && n <= pages.pageCount && !Task.isCancelled { _ = await pages.paint(n, width: width) }
        }
    }

    /// What is left around the page takes the colour of its edge, so the manual seems to fill its side of the window.
    private func paintBackdrop() {
        guard let color = best(shown)?.edge else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        layer?.backgroundColor = color
        CATransaction.commit()
    }

    // MARK: Turning a page

    /// Like in a ring binder: a page swings around its left edge, until it is out of sight or lies flat.
    private func turn(forward: Bool, to next: CGImage) {
        let flying = CALayer(), shade = CALayer()
        flying.bounds = CGRect(origin: .zero, size: size)
        flying.anchorPoint = CGPoint(x: 0, y: 0.5)
        flying.position = CGPoint(x: 0, y: size.height / 2)
        flying.contents = forward ? print.contents : next
        flying.contentsGravity = .resize
        flying.minificationFilter = .trilinear
        shade.frame = flying.bounds
        shade.backgroundColor = CGColor(gray: 0, alpha: 1)
        shade.opacity = 0
        flying.addSublayer(shade)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Going forward, the new page lies underneath from the start; going back, it covers the old one in the end.
        if forward { print.contents = next }
        sheet.insertSublayer(flying, above: print)
        turning = (flying, next)
        CATransaction.commit()

        func animation(_ path: String, _ flat: Double, _ upright: Double) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: path)
            a.fromValue = forward ? flat : upright
            a.toValue = forward ? upright : flat
            a.duration = 0.26
            a.timingFunction = forward ? CAMediaTimingFunction(controlPoints: 0.45, 0.05, 0.8, 0.7) : CAMediaTimingFunction(controlPoints: 0.2, 0.3, 0.3, 1)
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            return a
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak flying] in
            MainActor.assumeIsolated { if let self, let flying, self.turning?.layer === flying { self.land() } }
        }
        flying.add(animation("transform.rotation.y", 0, -.pi / 2), forKey: "turn")
        shade.add(animation("opacity", 0, 0.4), forKey: "turn")
        CATransaction.commit()
    }

    /// Ends the turn of a page.
    private func land() {
        guard let (flying, landing) = turning else { return }
        turning = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        print.contents = landing
        flying.removeFromSuperlayer()
        CATransaction.commit()
        sharpen()
        track(mouse)
    }

    // MARK: Zoom

    func obey(_ request: Reader.ZoomRequest) {
        guard request != obeyed else { return }
        obeyed = request
        zoom(to: request.factor == 0 ? 1 : zoom * request.factor, around: CGPoint(x: bounds.midX, y: bounds.midY), animated: true)
    }

    private func zoom(to wanted: CGFloat, around p: CGPoint, animated: Bool = false) {
        let fixed = sheetPoint(p)
        zoom = min(max(wanted, 1), 7)
        if zoom < 1.02 { zoom = 1 }
        let k = scale
        focus = CGPoint(x: fixed.x - (p.x - bounds.midX) / k, y: fixed.y - (p.y - bounds.midY) / k)
        place(animated: animated)
        sharpen(after: 0.12)
        updateTag()
    }

    override func magnify(with event: NSEvent) { zoom(to: zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil)) }

    override func smartMagnify(with event: NSEvent) { zoom(to: zoom > 1 ? 1 : 2.5, around: convert(event.locationInWindow, from: nil), animated: true) }

    override func scrollWheel(with event: NSEvent) {
        if zoom > 1 {
            focus.x -= event.scrollingDeltaX / scale
            focus.y += event.scrollingDeltaY / scale
            place()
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
            case "\u{1B}" where chooser != nil: chooser?.close()
            case "\u{1B}" where kept != nil: onPick(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: Pointer

    /// Where the pointer is, also if that is beside the view.
    private var mouse: CGPoint {
        #if DEBUG
        if let feigned { return feigned }
        #endif
        return window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? CGPoint(x: -1, y: -1)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { track(convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) {
        if chooser == nil { clearHit() }
        reader.turningSide = nil
        reader.isNearBottom = false
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with event: NSEvent) { setCursor() }

    private func setCursor() {
        if isDragging { NSCursor.closedHand.set() } else if hit != nil || reader.turningSide != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    func track(_ p: CGPoint) {
        // The piece in question stays lit while the user chooses what it is.
        guard chooser == nil, bounds.contains(p), turning == nil else { return }
        if isParked, hypot(p.x - closing.place.x, p.y - closing.place.y) < 20 { return }
        isParked = false
        let found = pagePoint(p).flatMap { reader.pointer?.hit(at: $0, page: shown, slack: 1.5 / max(1, zoom)) }
        if found != hit {
            hit = found
            stopTagging()
            light()
            point()
            if found != nil {
                tagging = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(0.3))
                    if !Task.isCancelled { self?.updateTag(force: true) }
                }
            }
        }
        let edge: Reader.Side? = found != nil || zoom > 1 ? nil : p.x < 60 && shown > 1 ? .left : p.x > bounds.width - 60 && shown < reader.pages.pageCount ? .right : nil
        if reader.turningSide != edge { reader.turningSide = edge }
        if reader.isNearBottom != (p.y < 72) { reader.isNearBottom = p.y < 72 }
        setCursor()
    }

    /// Tells what the pointer rests on. On its way there it crosses other pieces, which nobody wants to see.
    private func point(after delay: Duration = .milliseconds(90)) {
        pointing?.cancel()
        pointing = Task { [weak self] in
            if (try? await Task.sleep(for: delay)) != nil, let self { onPoint(hit) }
        }
    }

    /// Lights up the piece under the pointer, unless it is lit already because the camera is looking for it.
    private func light() { mark.show(hit == kept ? nil : hit.flatMap(outline)) }

    /// Keeps a piece lit, for as long as the camera is looking for it.
    func keepLit(_ piece: PiecePointer.Hit?) {
        let new = piece?.page == shown ? piece : nil
        guard new != kept else { return }
        kept = new
        keeper.show(new.flatMap(outline))
        light()
    }

    private func outline(_ hit: PiecePointer.Hit) -> CGPath? {
        let box = reader.pages.box(of: hit.page)
        var t = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        return reader.pointer?.outline(of: hit).copy(using: &t)
    }

    private func clearHit() {
        hit = nil
        mark.show(nil)
        stopTagging()
        point(after: .zero)
    }

    private func stopTagging() {
        tagging?.cancel()
        if reader.hover != nil { reader.hover = nil }
    }

    /// Where a piece is in the view.
    private func rect(of hit: PiecePointer.Hit) -> CGRect? {
        guard let box = outline(hit)?.boundingBoxOfPath, !box.isNull else { return nil }
        return CGRect(x: box.minX * scale + sheet.position.x, y: box.minY * scale + sheet.position.y, width: box.width * scale, height: box.height * scale)
    }

    private func updateTag(force: Bool = false) {
        guard force || reader.hover != nil, let hit, let r = rect(of: hit) else { return }
        let element = reader.element(of: hit)
        reader.hover = Reader.Hover(title: element?.name ?? "One of \(hit.candidates.count) pieces", detail: element.map { $0.number } ?? "Click to choose",
                                    rect: CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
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
        if chooser == nil, since > 0, since > NSEvent.doubleClickInterval || hypot(p.x - closing.place.x, p.y - closing.place.y) > 5 { return false }
        chooser?.close()
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !isDragging, hypot(p.x - start.x, p.y - start.y) < 4 { return }
        isDragging = true
        guard zoom > 1 else { return }
        clearHit()
        focus.x -= event.deltaX / scale
        focus.y += event.deltaY / scale
        place()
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

    // MARK: Picking

    func pick(_ hit: PiecePointer.Hit) { if let element = reader.element(of: hit) { go(to: element, hit) } else { ask(about: hit) } }

    /// Asks again about a piece that was taken for the wrong part.
    func settle(_ doubt: Reader.Doubt) {
        guard doubt != settled else { return }
        settled = doubt
        guard let about = doubt.hit, about.page == shown else { return }
        // Not in the middle of an update of the window.
        Task { [weak self] in self?.ask(about: about) }
    }

    /// Lets the user say which part a piece is. The printed parts boxes leave no doubt.
    private func ask(about hit: PiecePointer.Hit) {
        guard let r = rect(of: hit), let pointer = reader.pointer else { return }
        guard hit.identity != nil else { return pick(hit) }
        chooser?.close()
        isParked = false
        self.hit = hit
        light()
        stopTagging()
        let popover = NSPopover()
        // A click outside closes it.
        popover.behavior = .transient
        let content = NSHostingController(rootView: ChooserView(likely: hit.candidates.map { pointer.index.elements[$0] }, others: pointer.others(than: hit)) { [weak self, weak popover] element in
            guard let self else { return }
            isParked = true
            popover?.close()
            reader.remember(element, for: hit)
            go(to: element, hit)
        })
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.delegate = self
        popover.show(relativeTo: r.insetBy(dx: -3, dy: -3).intersection(bounds), of: self, preferredEdge: .maxY)
        chooser = popover
    }

    private func go(to element: ManualIndex.Element, _ hit: PiecePointer.Hit) {
        stopTagging()
        onPick(reader.target(element, from: hit))
        keepLit(hit)
        keeper.flash()
    }
}

#if DEBUG
extension PageCanvas {
    /// Whether the user is being asked which part a piece is.
    var isAsking: Bool { chooser != nil }
    /// What the question looks like.
    var question: NSView? { chooser?.contentViewController?.view }
    /// What lies under the pointer, whether or not anybody pays attention to it.
    var beneath: PiecePointer.Hit? { pagePoint(mouse).flatMap { reader.pointer?.hit(at: $0, page: shown, slack: 1.5) } }

    /// The first point of the open page, going down line by line, where there is a piece like this.
    func place(of isMeant: (PiecePointer.Hit) -> Bool) -> CGPoint? {
        for y in stride(from: bounds.maxY - 4, to: 0, by: -5) { for x in stride(from: CGFloat(4), to: bounds.maxX, by: 5) {
            let p = CGPoint(x: x, y: y)
            if let hit = pagePoint(p).flatMap({ reader.pointer?.hit(at: $0, page: shown) }), isMeant(hit) { return p }
        } }
        return nil
    }
}
#endif

extension PageCanvas: NSPopoverDelegate {
    /// The question is over as soon as it begins to fade away. The click that did it is still on its way to the page.
    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === chooser else { return }
        chooser = nil
        closing = (mouse, ProcessInfo.processInfo.systemUptime)
        if isParked || !bounds.contains(mouse) { clearHit() } else { track(mouse) }
    }
}

/// The glow on a piece: translucent fill, bright border, and a dark rim that keeps the border visible on light plastic.
final class PieceMark {
    let layer = CALayer()
    private let rim = CAShapeLayer()
    private let line = CAShapeLayer()

    /// Screen points per page point, to keep the border equally wide at any zoom.
    var scale: CGFloat = 1 {
        didSet {
            rim.lineWidth = 5 / scale
            line.lineWidth = 2.5 / scale
            line.shadowRadius = 5 / scale
        }
    }

    /// `fill` is how strongly it covers the piece.
    init(fill: CGFloat) {
        rim.fillColor = nil
        rim.strokeColor = CGColor(gray: 0, alpha: 0.4)
        line.fillColor = Theme.highlightNS.withAlphaComponent(fill).cgColor
        line.strokeColor = Theme.highlightNS.blended(withFraction: 0.35, of: .white)?.cgColor
        line.shadowColor = Theme.highlightNS.cgColor
        line.shadowOpacity = 0.9
        line.shadowOffset = .zero
        for l in [rim, line] {
            l.lineJoin = .round
            layer.addSublayer(l)
        }
        layer.opacity = 0
    }

    func show(_ new: CGPath?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let new { rim.path = new; line.path = new }
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(new == nil ? 0.12 : 0.06)
        layer.opacity = new == nil ? 0 : 1
        CATransaction.commit()
    }

    /// Confirms a click.
    func flash() {
        let a = CABasicAnimation(keyPath: "fillColor")
        a.fromValue = Theme.highlightNS.withAlphaComponent(0.95).cgColor
        a.duration = 0.35
        line.add(a, forKey: "flash")
    }
}
