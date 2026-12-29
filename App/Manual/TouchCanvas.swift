#if os(iOS)
import ManualKit
import SwiftUI
import UIKit

extension PageView: UIViewRepresentable {
    func makeUIView(context: Context) -> PageCanvas { TouchCanvas(reader: reader, onPick: pick, onPoint: point) }
    func updateUIView(_ canvas: PageCanvas, context: Context) { update(canvas) }
}

/// The page on an iPad. A tap picks a piece. A finger that stays on the page can look around with it: whatever is underneath lights up and tells its
/// name, and is picked as soon as the finger is lifted. A swipe turns the page, and two fingers zoom. A trackpad points like a mouse, and so does a
/// pencil that hovers.
final class TouchCanvas: PageCanvas, UIPopoverPresentationControllerDelegate {
    private let paper = CALayer()
    /// Where a pointer or a pencil hovers.
    private var hovering: CGPoint?
    private var hasSwiped = false
    /// Zoom and place of the fingers when they began to pinch.
    private var pinch = (zoom: CGFloat(1), place: CGPoint.zero)
    /// The question which part a piece is, for as long as it is open.
    private var chooser: UIViewController?

    override func makeGround() -> CALayer {
        clipsToBounds = true
        // On an iPad, points count from the top. In here they count from the bottom.
        paper.isGeometryFlipped = true
        layer.addSublayer(paper)
        isAccessibilityElement = true
        accessibilityTraits = .image
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(swiped)), press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        swipe.maximumNumberOfTouches = 1
        swipe.allowedScrollTypesMask = .all
        press.minimumPressDuration = 0.25
        for g in [UITapGestureRecognizer(target: self, action: #selector(tapped)), swipe, press, UIPinchGestureRecognizer(target: self, action: #selector(pinched)),
                  UIHoverGestureRecognizer(target: self, action: #selector(hovered))] { addGestureRecognizer(g) }
        return paper
    }

    override var pixels: CGFloat { traitCollection.displayScale > 0 ? traitCollection.displayScale : 2 }
    override var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    override var foot: CGFloat { PageSlider.height }
    override var mouse: CGPoint { hovering ?? super.mouse }
    /// A finger is wider than a pointer.
    override var slack: CGFloat { hovering == nil ? 5 : 1.5 }
    override func describe(_ text: String) { accessibilityLabel = text }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sharpen()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paper.frame = bounds
        CATransaction.commit()
        place()
        sharpen(after: 0.12)
    }

    // MARK: Fingers

    private func place(of g: UIGestureRecognizer) -> CGPoint {
        let p = g.location(in: self)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = place(of: g)
        isParked = false
        if let piece = piece(at: p) { pick(piece) }
        else if let side = side(at: p) { reader.turn(by: side == .right ? 1 : -1) }
        else if kept != nil { onPick(nil) }
    }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            isParked = false
            track(place(of: g))
        case .ended:
            if let hit { pick(hit) }
            leave()
        default: leave()
        }
    }

    /// Nothing points at the page any more.
    private func leave() {
        if !isAsking { clearHit() }
        reader.turningSide = nil
    }

    @objc private func swiped(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        if g.state == .began { hasSwiped = false; leave() }
        if zoom > 1 {
            move(by: CGSize(width: d.x, height: -d.y))
            g.setTranslation(.zero, in: self)
        } else if !hasSwiped, abs(d.x) > 45, abs(d.x) > abs(d.y) {
            // One page per swipe, however long it is.
            hasSwiped = true
            reader.turn(by: d.x < 0 ? 1 : -1)
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        let p = place(of: g)
        if g.state == .began { pinch = (zoom, p); leave() }
        // When one finger is lifted, the middle between them jumps.
        guard [.began, .changed].contains(g.state), g.numberOfTouches > 1 else { return }
        move(by: CGSize(width: p.x - pinch.place.x, height: p.y - pinch.place.y))
        pinch.place = p
        zoom(to: pinch.zoom * g.scale, around: p)
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            hovering = place(of: g)
            track(hovering!)
        default:
            hovering = nil
            leave()
        }
    }

    // MARK: The question which part a piece is

    override var isAsking: Bool { chooser != nil }

    override func open(_ question: ChooserView, at piece: CGRect) {
        guard let below = window?.rootViewController else { return }
        let content = UIHostingController(rootView: question)
        content.sizingOptions = .preferredContentSize
        content.modalPresentationStyle = .popover
        content.popoverPresentationController?.sourceView = self
        content.popoverPresentationController?.sourceRect = CGRect(x: piece.minX, y: bounds.height - piece.maxY, width: piece.width, height: piece.height)
        content.popoverPresentationController?.delegate = self
        chooser = content
        below.present(content, animated: true)
    }

    override func closeQuestion() {
        guard let old = chooser else { return }
        chooser = nil
        old.dismiss(animated: true)
        endQuestion()
    }

    /// A tap outside closes it.
    func presentationControllerDidDismiss(_ presentation: UIPresentationController) {
        guard presentation.presentedViewController === chooser else { return }
        chooser = nil
        endQuestion()
    }

    /// It stays next to the piece in a narrow window too, instead of covering everything.
    func adaptivePresentationStyle(for presentation: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
}
#endif
