import ManualKit
import QuartzCore
import SwiftUI

/// One page of the manual, as large as its side of the window allows, with the piece under the pointer lit up.
struct PageView {
    let reader: Reader
    /// The piece the camera is looking for, which stays lit.
    let picked: PiecePointer.Hit?
    /// A piece was picked, or put away again.
    let pick: (PieceTarget?) -> Void
    /// The pointer has come to rest on a piece, or has left it.
    let point: (PiecePointer.Hit?) -> Void

    func update(_ canvas: PageCanvas) {
        canvas.show(page: reader.page)
        canvas.keepLit(picked)
        canvas.obey(reader.zoomRequest)
        canvas.settle(reader.doubt)
    }
}

/// What the page looks like and which piece is where, whatever people point with: `MouseCanvas` adds the mouse of a Mac, and `TouchCanvas` the
/// fingers on an iPad. Points in the view count from its bottom left corner, like those on the pages.
class PageCanvas: PlatformView {
    let reader: Reader
    let onPick: (PieceTarget?) -> Void
    private let onPoint: (PiecePointer.Hit?) -> Void

    /// Everything that moves and zooms together, laid out in page points.
    private let sheet = CALayer()
    private let print = CALayer()
    private let mark = PieceMark(fill: 0.42)
    /// Stays on the piece the camera is looking for.
    private let keeper = PieceMark(fill: 0.3)
    /// The page that is being turned.
    private var turning: (layer: CALayer, landing: CGImage)?
    private weak var ground: CALayer?

    private var shown = 0
    private(set) var zoom: CGFloat = 1
    /// The point of the page in the middle of the view.
    private var focus = CGPoint.zero
    /// The piece that is pointed at.
    private(set) var hit: PiecePointer.Hit?
    /// The one that stays lit.
    private(set) var kept: PiecePointer.Hit?
    private var obeyed = Reader.ZoomRequest()
    private var settled = Reader.Doubt()
    private var tagging: Task<Void, Never>?
    private var pointing: Task<Void, Never>?
    private var sharpening: Task<Void, Never>?
    /// Where the pointer was when the last question was closed, and when that was, in the time of events.
    private(set) var closing = (place: CGPoint.zero, time: TimeInterval.zero)
    /// The question was answered, and the pointer still is where the answer was. Nobody has pointed at what lies underneath.
    var isParked = false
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
        let ground = makeGround()
        self.ground = ground
        sheet.anchorPoint = .zero
        sheet.bounds = CGRect(origin: .zero, size: size)
        // Gives turning pages depth.
        sheet.sublayerTransform.m34 = -1 / (size.width * 5)
        print.frame = sheet.bounds
        print.contentsGravity = .resize
        print.minificationFilter = .trilinear
        for l in [print, keeper.layer, mark.layer] { sheet.addSublayer(l) }
        ground.addSublayer(sheet)
        reader.pages.paintThumbnails(around: reader.page)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: What a Mac and an iPad do in their own ways

    /// The layer that everything lies on. Its points count from the bottom left corner.
    func makeGround() -> CALayer { fatalError("Every kind of canvas has its own") }
    /// Pixels per point.
    var pixels: CGFloat { 2 }
    /// Where the pointer is, also if that is beside the view.
    var mouse: CGPoint { CGPoint(x: -1, y: -1) }
    var reducesMotion: Bool { false }
    /// Is kept free at the bottom, for the page slider.
    var foot: CGFloat { 0 }
    func setCursor() {}
    func describe(_ text: String) {}
    /// Whether the user is being asked which part a piece is.
    var isAsking: Bool { false }
    /// Puts the question next to a piece.
    func open(_ question: ChooserView, at piece: CGRect) {}
    /// Takes it away. Whenever it is gone, whoever did that, `endQuestion` has to be called.
    func closeQuestion() {}

    // MARK: Geometry

    /// Where the page may be.
    private var room: CGRect { CGRect(x: 0, y: foot, width: bounds.width, height: max(1, bounds.height - foot)) }

    /// View points per page point. A whole number of pixels per page keeps lines crisp.
    var scale: CGFloat {
        let fit = min(room.width / size.width, room.height / size.height)
        return max(1, (size.width * fit * zoom * pixels).rounded(.down)) / (size.width * pixels)
    }

    /// Applies zoom and position, keeping the page inside the view.
    func place(animated: Bool = false) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let k = scale, room = room
        func settle(_ v: CGFloat, _ length: CGFloat, _ room: CGFloat) -> CGFloat { room >= length - 0.5 ? length / 2 : min(max(v, room / 2), length - room / 2) }
        focus = CGPoint(x: settle(focus.x, size.width, room.width / k), y: settle(focus.y, size.height, room.height / k))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.22)
        sheet.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        sheet.position = CGPoint(x: ((room.midX - focus.x * k) * pixels).rounded() / pixels, y: ((room.midY - focus.y * k) * pixels).rounded() / pixels)
        mark.scale = k
        keeper.scale = k
        CATransaction.commit()
    }

    /// Moves a page that is larger than the view.
    func move(by d: CGSize) {
        focus.x -= d.width / scale
        focus.y -= d.height / scale
        place()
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
        closeQuestion()
        land()
        let old = shown
        shown = number
        clearHit()
        keepLit(nil)
        describe("Manual, \(reader.title(ofPage: number))")

        if old > 0, abs(number - old) == 1, zoom == 1, window != nil, !reducesMotion, let next = best(number)?.image, print.contents != nil {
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
    func sharpen(after delay: Double = 0) {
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
        ground?.backgroundColor = color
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
        zoom(to: request.factor == 0 ? 1 : zoom * request.factor, around: CGPoint(x: room.midX, y: room.midY), animated: true)
    }

    func zoom(to wanted: CGFloat, around p: CGPoint, animated: Bool = false) {
        let fixed = sheetPoint(p)
        zoom = min(max(wanted, 1), 7)
        if zoom < 1.02 { zoom = 1 }
        let k = scale
        focus = CGPoint(x: fixed.x - (p.x - room.midX) / k, y: fixed.y - (p.y - room.midY) / k)
        place(animated: animated)
        sharpen(after: 0.12)
        updateTag()
    }

    // MARK: Pointer

    func track(_ p: CGPoint) {
        // The piece in question stays lit while the user chooses what it is.
        guard !isAsking, bounds.contains(p), turning == nil else { return }
        if isParked, hypot(p.x - closing.place.x, p.y - closing.place.y) < 20 { return }
        isParked = false
        let found = piece(at: p)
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
        let edge = found == nil ? side(at: p) : nil
        if reader.turningSide != edge { reader.turningSide = edge }
        if reader.isNearBottom != (p.y < 72) { reader.isNearBottom = p.y < 72 }
        setCursor()
    }

    /// The piece at a point of the view.
    func piece(at p: CGPoint) -> PiecePointer.Hit? { pagePoint(p).flatMap { reader.pointer?.hit(at: $0, page: shown, slack: slack / max(1, zoom)) } }
    /// How far beside a piece still counts, in points of the page.
    var slack: CGFloat { 1.5 }

    /// The edge at which a click turns the page.
    func side(at p: CGPoint) -> Reader.Side? { zoom > 1 ? nil : p.x < 60 && shown > 1 ? .left : p.x > bounds.width - 60 && shown < reader.pages.pageCount ? .right : nil }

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

    /// Nothing is pointed at any more.
    func clearHit() {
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
        let tag = reader.tag(for: hit, .here)
        reader.hover = Reader.Hover(title: tag.title, detail: tag.detail, rect: CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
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
    func ask(about hit: PiecePointer.Hit) {
        guard let r = rect(of: hit), let pointer = reader.pointer else { return }
        guard hit.identity != nil else { return pick(hit) }
        closeQuestion()
        isParked = false
        self.hit = hit
        light()
        stopTagging()
        open(ChooserView(likely: hit.candidates.map { pointer.index.elements[$0] }, others: pointer.others(than: hit)) { [weak self] element in
            guard let self else { return }
            isParked = true
            closeQuestion()
            reader.remember(element, for: hit)
            go(to: element, hit)
        }, at: r.insetBy(dx: -3, dy: -3).intersection(bounds))
    }

    /// The question is over as soon as it begins to fade away. The click that did it is still on its way to the page.
    func endQuestion() {
        closing = (mouse, ProcessInfo.processInfo.systemUptime)
        if isParked || !bounds.contains(mouse) { clearHit() } else { track(mouse) }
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
    /// What lies under the pointer, whether or not anybody pays attention to it.
    var beneath: PiecePointer.Hit? { pagePoint(mouse).flatMap { reader.pointer?.hit(at: $0, page: shown, slack: 1.5) } }

    /// The first point of the open page, going down line by line, where there is a piece like this.
    func place(of isMeant: (PiecePointer.Hit) -> Bool) -> CGPoint? {
        for y in stride(from: bounds.height - 4, to: 0, by: -5) { for x in stride(from: CGFloat(4), to: bounds.width, by: 5) {
            let p = CGPoint(x: x, y: y)
            if let hit = pagePoint(p).flatMap({ reader.pointer?.hit(at: $0, page: shown) }), isMeant(hit) { return p }
        } }
        return nil
    }
}
#endif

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
        line.fillColor = Theme.highlightCG.copy(alpha: fill)
        line.strokeColor = Theme.borderCG
        line.shadowColor = Theme.highlightCG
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
        a.fromValue = Theme.highlightCG.copy(alpha: 0.95)
        a.duration = 0.35
        line.add(a, forKey: "flash")
    }
}
