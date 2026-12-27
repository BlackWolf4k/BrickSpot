import AppKit
import ManualKit
import SwiftUI

/// Two facing pages that fill the window, with the piece under the pointer lit up.
struct SpreadView: NSViewRepresentable {
    let reader: Reader
    /// False while something else covers the manual.
    let isActive: Bool
    /// A piece was picked; the point is a share of the window, from the top left.
    let look: (PieceTarget, UnitPoint) -> Void

    func makeNSView(context: Context) -> SpreadCanvas { SpreadCanvas(reader: reader, look: look) }

    func updateNSView(_ canvas: SpreadCanvas, context: Context) {
        canvas.show(reader.spread)
        canvas.isActive = isActive
        canvas.obey(reader.zoomRequest)
        canvas.settle(reader.doubt)
    }
}

final class SpreadCanvas: NSView {
    private let reader: Reader
    private let look: (PieceTarget, UnitPoint) -> Void

    /// Everything that moves and zooms together, laid out in page points with the spine in the middle.
    private let book = CALayer()
    /// The window left of the spine, behind the pages.
    private let leftSide = CALayer()
    private let leftPage = CALayer()
    private let rightPage = CALayer()
    private let fold = CAGradientLayer()
    private let mark = PieceMark()
    private var flipper: CATransformLayer?

    private var shown = -1
    private var zoom: CGFloat = 1
    /// The point of the book in the middle of the view.
    private var focus = CGPoint.zero
    private var hit: PiecePointer.Hit?
    private var pressed: CGPoint?
    private var isDragging = false
    private var swiped: CGFloat = 0
    private var hasSwiped = false
    private var lastWheelTurn = Date.distantPast
    private var obeyed = Reader.ZoomRequest()
    private var settled = Reader.Doubt()
    private var tagging: Task<Void, Never>?
    private var sharpening: Task<Void, Never>?
    private var chooser: NSPopover?

    var isActive = true {
        didSet {
            guard isActive != oldValue else { return }
            if isActive { window?.makeFirstResponder(self) } else { stopTagging() }
        }
    }

    private var page: CGSize { reader.pages.pageSize }

    init(reader: Reader, look: @escaping (PieceTarget, UnitPoint) -> Void) {
        self.reader = reader
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true

        book.anchorPoint = .zero
        book.bounds = CGRect(x: 0, y: 0, width: page.width * 2, height: page.height)
        // Gives turning pages depth.
        book.sublayerTransform.m34 = -1 / (page.width * 5)
        for (sheet, x) in [(leftPage, 0), (rightPage, page.width)] {
            sheet.frame = CGRect(x: x, y: 0, width: page.width, height: page.height)
            sheet.contentsGravity = .resize
            sheet.minificationFilter = .trilinear
            book.addSublayer(sheet)
        }
        // Longer than the pages, so that it also crosses the margin above and below them.
        fold.frame = CGRect(x: page.width * 0.94, y: -page.height, width: page.width * 0.12, height: page.height * 3)
        fold.startPoint = CGPoint(x: 0, y: 0.5)
        fold.endPoint = CGPoint(x: 1, y: 0.5)
        fold.colors = [0, 0.04, 0.17, 0.04, 0].map { CGColor(gray: 0, alpha: $0) }
        fold.locations = [0, 0.3, 0.5, 0.7, 1]
        book.addSublayer(fold)
        book.addSublayer(mark.layer)
        layer?.addSublayer(leftSide)
        layer?.addSublayer(book)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        reader.pages.paintThumbnails()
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
        let fit = min(bounds.width / (page.width * 2), bounds.height / page.height)
        return max(1, (page.width * fit * zoom * pixels).rounded(.down)) / (page.width * pixels)
    }

    /// The part of the book that has pages: everything, or one half for the covers.
    private var printed: CGRect {
        let spread = reader.layout.spread(max(0, shown))
        guard spread.isSingle else { return CGRect(x: 0, y: 0, width: page.width * 2, height: page.height) }
        return CGRect(x: spread.right != nil ? page.width : 0, y: 0, width: page.width, height: page.height)
    }

    /// Applies zoom and position, keeping the pages inside the window.
    private func place(animated: Bool = false) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let k = scale, room = CGSize(width: bounds.width / k, height: bounds.height / k), area = printed
        func settle(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat, _ size: CGFloat) -> CGFloat {
            size >= high - low - 0.5 ? (low + high) / 2 : min(max(v, low + size / 2), high - size / 2)
        }
        focus = CGPoint(x: settle(focus.x, area.minX, area.maxX, room.width), y: settle(focus.y, area.minY, area.maxY, room.height))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.22)
        book.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        book.position = CGPoint(x: ((bounds.midX - focus.x * k) * pixels).rounded() / pixels, y: ((bounds.midY - focus.y * k) * pixels).rounded() / pixels)
        leftSide.frame = CGRect(x: 0, y: 0, width: max(0, book.position.x + page.width * k), height: bounds.height)
        mark.scale = k
        CATransaction.commit()
    }

    private func bookPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - book.position.x) / scale, y: (p.y - book.position.y) / scale) }

    /// Page number and position on it, in the PDF's own coordinates.
    private func pagePoint(_ p: CGPoint) -> (page: Int, point: CGPoint)? {
        let b = bookPoint(p), spread = reader.layout.spread(max(0, shown)), isRight = b.x >= page.width
        guard b.x >= 0, b.y >= 0, b.x < page.width * 2, b.y < page.height, let number = isRight ? spread.right : spread.left else { return nil }
        let box = reader.pages.box(of: number)
        return (number, CGPoint(x: b.x - (isRight ? page.width : 0) + box.minX, y: b.y + box.minY))
    }

    private func bookTransform(ofPage number: Int) -> CGAffineTransform {
        let box = reader.pages.box(of: number)
        return CGAffineTransform(translationX: (number % 2 == 1 ? page.width : 0) - box.minX, y: -box.minY)
    }

    // MARK: Pages

    func show(_ number: Int) {
        guard number != shown else { return }
        finishFlip()
        let old = shown, from = reader.layout.spread(max(0, old)), to = reader.layout.spread(number)
        shown = number
        clearHit()
        chooser?.close()
        setAccessibilityLabel("Manual, \(reader.title(ofSpread: number))")

        let turnsOnePage = old >= 0 && abs(number - old) == 1 && !from.isSingle && !to.isSingle && zoom == 1 && window != nil
        if turnsOnePage, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let next = pictures(of: to) {
            flip(forward: number > old, to: next)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            leftPage.contents = to.left.flatMap { best($0)?.image }
            rightPage.contents = to.right.flatMap { best($0)?.image }
            CATransaction.commit()
        }
        fold.isHidden = to.isSingle
        leftPage.isHidden = to.left == nil
        rightPage.isHidden = to.right == nil
        place()
        paintBackdrop()
        sharpen()
    }

    private var pageWidth: Int { min(3600, Int((page.width * scale * pixels).rounded())) }

    /// The sharpest version of a page that needs no waiting.
    private func best(_ number: Int) -> PageStore.Painted? { reader.pages.ready(number, width: pageWidth) ?? reader.pages.thumbnail(number) }

    private func pictures(of spread: BookLayout.Spread) -> (left: CGImage, right: CGImage)? {
        guard let l = spread.left.flatMap(best), let r = spread.right.flatMap(best) else { return nil }
        return (l.image, r.image)
    }

    /// Paints the visible pages at screen resolution, then the neighbours, so that turning a page never waits.
    private func sharpen(after delay: Double = 0) {
        sharpening?.cancel()
        guard shown >= 0, bounds.width > 0 else { return }
        sharpening = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            let width = pageWidth, number = shown, spread = reader.layout.spread(number), pages = reader.pages
            async let left = pages.paint(optional: spread.left, width: width)
            async let right = pages.paint(optional: spread.right, width: width)
            let (l, r) = await (left, right)
            guard !Task.isCancelled, number == shown else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if flipper == nil {
                if let l { leftPage.contents = l.image }
                if let r { rightPage.contents = r.image }
            }
            CATransaction.commit()
            paintBackdrop()
            guard zoom == 1 else { return }
            for n in [number + 1, number - 1] where n >= 0 && n < reader.layout.spreadCount {
                for p in reader.layout.spread(n).pages where !Task.isCancelled { _ = await pages.paint(p, width: width) }
            }
        }
    }

    /// The window around the pages takes the edge colour of the page next to it, so the manual seems to fill it.
    private func paintBackdrop() {
        let spread = reader.layout.spread(max(0, shown)), left = spread.left.flatMap { best($0)?.edge }, right = spread.right.flatMap { best($0)?.edge }
        guard let color = right ?? left else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        layer?.backgroundColor = color
        leftSide.backgroundColor = left ?? color
        CATransaction.commit()
    }

    // MARK: Turning a page

    private func flip(forward: Bool, to next: (left: CGImage, right: CGImage)) {
        let sheet = CATransformLayer(), size = CGRect(origin: .zero, size: page)
        sheet.bounds = size
        sheet.anchorPoint = CGPoint(x: forward ? 0 : 1, y: 0.5)
        sheet.position = CGPoint(x: page.width, y: page.height / 2)
        func face(_ contents: Any?, turned: Bool) -> (CALayer, CALayer) {
            let face = CALayer(), shade = CALayer()
            face.frame = size
            face.contents = contents
            face.isDoubleSided = false
            if turned { face.transform = CATransform3DMakeRotation(.pi, 0, 1, 0) }
            shade.frame = size
            shade.backgroundColor = CGColor(gray: 0, alpha: 1)
            shade.opacity = 0
            face.addSublayer(shade)
            return (face, shade)
        }
        let (front, frontShade) = face(forward ? rightPage.contents : leftPage.contents, turned: false)
        let (back, backShade) = face(forward ? next.left : next.right, turned: true)
        sheet.sublayers = [back, front]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The page that comes into view lies underneath from the start; the other half is covered at the end.
        if forward { rightPage.contents = next.right } else { leftPage.contents = next.left }
        book.insertSublayer(sheet, below: mark.layer)
        flipper = sheet
        CATransaction.commit()

        let duration = 0.34, timing = CAMediaTimingFunction(controlPoints: 0.4, 0.05, 0.25, 1)
        let turn = CABasicAnimation(keyPath: "transform.rotation.y")
        turn.fromValue = 0
        turn.toValue = forward ? -Double.pi : Double.pi
        func darken(_ from: Float, _ to: Float) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = to
            return a
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak sheet] in
            MainActor.assumeIsolated { if let self, let sheet, self.flipper === sheet { self.finishFlip() } }
        }
        for (layer, animation) in [(sheet as CALayer, turn), (frontShade, darken(0, 0.35)), (backShade, darken(0.35, 0))] {
            animation.duration = duration
            animation.timingFunction = timing
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "turn")
        }
        CATransaction.commit()
        landing = next
    }

    private var landing: (left: CGImage, right: CGImage)?

    private func finishFlip() {
        guard let sheet = flipper, let next = landing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftPage.contents = next.left
        rightPage.contents = next.right
        sheet.removeFromSuperlayer()
        CATransaction.commit()
        flipper = nil
        landing = nil
        sharpen()
        if let window, isActive { track(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    // MARK: Zoom

    func obey(_ request: Reader.ZoomRequest) {
        guard request != obeyed else { return }
        obeyed = request
        zoom(to: request.factor == 0 ? 1 : zoom * request.factor, around: CGPoint(x: bounds.midX, y: bounds.midY), animated: true)
    }

    private func zoom(to wanted: CGFloat, around p: CGPoint, animated: Bool = false) {
        let fixed = bookPoint(p)
        zoom = min(max(wanted, 1), 7)
        if zoom < 1.02 { zoom = 1 }
        let k = scale
        focus = CGPoint(x: fixed.x - (p.x - bounds.midX) / k, y: fixed.y - (p.y - bounds.midY) / k)
        place(animated: animated)
        sharpen(after: 0.12)
        updateTag()
    }

    override func magnify(with event: NSEvent) {
        guard isActive else { return }
        zoom(to: zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        guard isActive else { return }
        zoom(to: zoom > 1 ? 1 : 2.5, around: convert(event.locationInWindow, from: nil), animated: true)
    }

    override func scrollWheel(with event: NSEvent) {
        guard isActive else { return }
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

    override func swipe(with event: NSEvent) {
        if isActive, event.deltaX != 0 { reader.turn(by: event.deltaX < 0 ? 1 : -1) }
    }

    override func keyDown(with event: NSEvent) {
        guard isActive else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .rightArrow, .downArrow, .pageDown: reader.turn(by: 1)
        case .leftArrow, .upArrow, .pageUp: reader.turn(by: -1)
        case .home: reader.show(0)
        case .end: reader.show(reader.layout.spreadCount - 1)
        default:
            if event.charactersIgnoringModifiers == " " { reader.turn(by: event.modifierFlags.contains(.shift) ? -1 : 1) } else { super.keyDown(with: event) }
        }
    }

    // MARK: Pointer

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
    }

    override func cursorUpdate(with event: NSEvent) { setCursor() }

    private func setCursor() {
        guard isActive else { return }
        if isDragging { NSCursor.closedHand.set() } else if hit != nil || reader.turningSide != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    func track(_ p: CGPoint) {
        // The piece in question stays lit while the user chooses what it is.
        guard isActive, chooser == nil, bounds.contains(p), flipper == nil else { return }
        let found = pagePoint(p).flatMap { reader.pointer?.hit(at: $0.point, page: $0.page, slack: 1.5 / max(1, zoom)) }
        if found != hit {
            hit = found
            stopTagging()
            if let found {
                mark.show(outline(found))
                tagging = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(0.3))
                    if !Task.isCancelled { self?.updateTag(force: true) }
                }
            } else { mark.show(nil) }
        }
        let edge: Reader.Side? = found != nil || zoom > 1 ? nil : p.x < 60 && shown > 0 ? .left : p.x > bounds.width - 60 && shown < reader.layout.spreadCount - 1 ? .right : nil
        if reader.turningSide != edge { reader.turningSide = edge }
        if reader.isNearBottom != (p.y < 72) { reader.isNearBottom = p.y < 72 }
        setCursor()
    }

    private func outline(_ hit: PiecePointer.Hit) -> CGPath? {
        var t = bookTransform(ofPage: hit.page)
        return reader.pointer?.outline(of: hit).copy(using: &t)
    }

    private func clearHit() {
        hit = nil
        mark.show(nil)
        stopTagging()
    }

    private func stopTagging() {
        tagging?.cancel()
        if reader.hover != nil { reader.hover = nil }
    }

    /// Where the marked piece is in the view.
    private var markedRect: CGRect? {
        guard let box = mark.path?.boundingBoxOfPath, !box.isNull else { return nil }
        return CGRect(x: box.minX * scale + book.position.x, y: box.minY * scale + book.position.y, width: box.width * scale, height: box.height * scale)
    }

    private func updateTag(force: Bool = false) {
        guard force || reader.hover != nil, let hit, let r = markedRect else { return }
        let element = reader.element(of: hit)
        reader.hover = Reader.Hover(title: element?.name ?? "One of \(hit.candidates.count) pieces", detail: element.map { $0.number } ?? "Click to choose",
                                    rect: CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
    }

    override func mouseDown(with event: NSEvent) {
        guard isActive else { return }
        window?.makeFirstResponder(self)
        pressed = convert(event.locationInWindow, from: nil)
        isDragging = false
        track(pressed!)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isActive, let start = pressed else { return }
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
        guard isActive, pressed != nil, !isDragging else { return }
        if let hit, event.modifierFlags.contains(.control) { ask(about: hit) } else if let hit { pick(hit) } else if let side = reader.turningSide { reader.turn(by: side == .right ? 1 : -1) }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard isActive else { return }
        track(convert(event.locationInWindow, from: nil))
        if let hit { ask(about: hit) }
    }

    // MARK: Picking

    func pick(_ hit: PiecePointer.Hit) {
        guard let r = markedRect else { return }
        if let element = reader.element(of: hit) { go(to: element, hit, from: r) } else { ask(about: hit) }
    }

    /// Asks again about a piece that was taken for the wrong part, as soon as the manual is in view.
    func settle(_ doubt: Reader.Doubt) {
        guard doubt != settled else { return }
        settled = doubt
        guard let about = doubt.hit else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.4))
            guard let self, isActive, reader.layout.spread(max(0, shown)).pages.contains(about.page) else { return }
            hit = about
            mark.show(outline(about))
            ask(about: about)
        }
    }

    /// Lets the user say which part a piece is. The printed parts boxes leave no doubt.
    private func ask(about hit: PiecePointer.Hit) {
        guard let r = markedRect, let pointer = reader.pointer else { return }
        guard hit.identity != nil else { return pick(hit) }
        stopTagging()
        chooser?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let content = NSHostingController(rootView: ChooserView(likely: hit.candidates.map { pointer.index.elements[$0] }, others: pointer.others(than: hit)) { [weak self, weak popover] element in
            popover?.close()
            guard let self else { return }
            reader.remember(element, for: hit)
            go(to: element, hit, from: r)
        })
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.delegate = self
        popover.show(relativeTo: r.insetBy(dx: -3, dy: -3).intersection(bounds), of: self, preferredEdge: .maxY)
        chooser = popover
    }

    private func go(to element: ManualIndex.Element, _ hit: PiecePointer.Hit, from r: CGRect) {
        stopTagging()
        mark.flash()
        look(reader.target(element, from: hit), UnitPoint(x: r.midX / bounds.width, y: 1 - r.midY / bounds.height))
    }
}

extension SpreadCanvas: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === chooser else { return }
        chooser = nil
        guard isActive, let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p) { track(p) } else { clearHit() }
    }
}

/// The glow on a piece: translucent fill, bright border, and a dark rim that keeps the border visible on light plastic.
final class PieceMark {
    let layer = CALayer()
    private let rim = CAShapeLayer()
    private let line = CAShapeLayer()
    private(set) var path: CGPath?

    /// Screen points per page point, to keep the border equally wide at any zoom.
    var scale: CGFloat = 1 {
        didSet {
            rim.lineWidth = 5 / scale
            line.lineWidth = 2.5 / scale
            line.shadowRadius = 5 / scale
        }
    }

    init() {
        rim.fillColor = nil
        rim.strokeColor = CGColor(gray: 0, alpha: 0.4)
        line.fillColor = Theme.highlightNS.withAlphaComponent(0.42).cgColor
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
        path = new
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
