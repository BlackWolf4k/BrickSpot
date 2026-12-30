import QuartzCore
import SwiftUI

/// The live picture, or a part of it. It fills the whole frame, which must have its proportions.
struct LivePreview {
    let layer: CALayer
    /// Quarter turns to the right.
    var turns = 0
    var zoom = Zoom()
}

#if os(macOS)
extension LivePreview: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerHost { LayerHost() }
    func updateNSView(_ view: LayerHost, context: Context) { view.show(layer, turns: turns, zoom) }
}
#else
extension LivePreview: UIViewRepresentable {
    func makeUIView(context: Context) -> LayerHost { LayerHost() }
    func updateUIView(_ view: LayerHost, context: Context) { view.show(layer, turns: turns, zoom) }
}
#endif

final class LayerHost: PlatformView {
    private var shown: CALayer?
    private var turns = 0
    private var zoom = Zoom()

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        #endif
        ground?.masksToBounds = true
    }

    private var ground: CALayer? { layer }

    required init?(coder: NSCoder) { nil }

    func show(_ picture: CALayer, turns: Int, _ zoom: Zoom) {
        if picture.superlayer !== ground {
            shown?.removeFromSuperlayer()
            ground?.addSublayer(picture)
            shown = picture
        }
        self.turns = turns
        self.zoom = zoom
        place()
    }

    #if os(macOS)
    override func layout() {
        super.layout()
        place()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }
    #endif

    private func place() {
        guard let shown else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let k = zoom.scale, size = turns % 2 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        // Where the middle of the whole picture is, from the top left.
        var middle = CGPoint(x: (0.5 - zoom.corner.x) * k * bounds.width, y: (0.5 - zoom.corner.y) * k * bounds.height)
        // On a Mac, layers count upwards and angles to the left, on an iPad downwards and to the right.
        #if os(macOS)
        let right: CGFloat = -1
        middle.y = bounds.height - middle.y
        #else
        let right: CGFloat = 1
        #endif
        shown.setAffineTransform(.identity)
        shown.frame = CGRect(x: middle.x - size.width * k / 2, y: middle.y - size.height * k / 2, width: size.width * k, height: size.height * k)
        shown.setAffineTransform(CGAffineTransform(rotationAngle: right * CGFloat(turns) * .pi / 2))
        CATransaction.commit()
    }
}

#if os(iOS)
/// Follows which way up an iPad is held, and tells how many quarter turns to the right the picture of its own camera needs then, so that the screen
/// shows the table as if one could look through it.
struct HoldWatcher: UIViewRepresentable {
    let tell: (Int) -> Void

    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ view: Watcher, context: Context) { view.tell = tell }

    final class Watcher: UIView {
        var tell: (Int) -> Void = { _ in }
        private var watching: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watching = window?.windowScene?.observe(\.effectiveGeometry, options: .initial) { [weak self] scene, _ in
                MainActor.assumeIsolated { self?.tell(Self.turns(scene.effectiveGeometry.interfaceOrientation)) }
            }
        }

        private static func turns(_ o: UIInterfaceOrientation) -> Int { switch o { case .portrait: 1; case .landscapeLeft: 2; case .portraitUpsideDown: 3; default: 0 } }
    }
}
#endif
