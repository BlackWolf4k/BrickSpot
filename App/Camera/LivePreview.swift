import QuartzCore
import SwiftUI

/// The live picture. It fills the whole frame, which must have its proportions.
struct LivePreview: NSViewRepresentable {
    let layer: CALayer
    /// Quarter turns to the right.
    var turns = 0

    func makeNSView(context: Context) -> LayerHost { LayerHost() }
    func updateNSView(_ view: LayerHost, context: Context) { view.show(layer, turns: turns) }
}

final class LayerHost: NSView {
    private var shown: CALayer?
    private var turns = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ picture: CALayer, turns: Int) {
        if picture.superlayer !== layer {
            shown?.removeFromSuperlayer()
            layer?.addSublayer(picture)
            shown = picture
        }
        self.turns = turns
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard let shown else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = turns % 2 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        shown.setAffineTransform(.identity)
        shown.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        // Layers count angles to the left.
        shown.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2))
        CATransaction.commit()
    }
}
