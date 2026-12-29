import QuartzCore
import SwiftUI

/// The live picture. It fills the whole frame, which must have its proportions.
struct LivePreview {
    let layer: CALayer
    /// Quarter turns to the right.
    var turns = 0
}

#if os(macOS)
extension LivePreview: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerHost { LayerHost() }
    func updateNSView(_ view: LayerHost, context: Context) { view.show(layer, turns: turns) }
}
#else
extension LivePreview: UIViewRepresentable {
    func makeUIView(context: Context) -> LayerHost { LayerHost() }
    func updateUIView(_ view: LayerHost, context: Context) { view.show(layer, turns: turns) }
}
#endif

final class LayerHost: PlatformView {
    private var shown: CALayer?
    private var turns = 0

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        #endif
        ground?.masksToBounds = true
    }

    private var ground: CALayer? { layer }

    required init?(coder: NSCoder) { nil }

    func show(_ picture: CALayer, turns: Int) {
        if picture.superlayer !== ground {
            shown?.removeFromSuperlayer()
            ground?.addSublayer(picture)
            shown = picture
        }
        self.turns = turns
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
        let size = turns % 2 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        shown.setAffineTransform(.identity)
        shown.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        // On a Mac, layers count angles to the left, on an iPad to the right.
        #if os(macOS)
        let right: CGFloat = -1
        #else
        let right: CGFloat = 1
        #endif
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
