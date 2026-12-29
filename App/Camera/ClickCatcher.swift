#if os(macOS) && !RELEASE
import SwiftUI

/// Takes double-clicks and right-clicks with their exact place, which SwiftUI menus do not tell.
struct ClickCatcher: NSViewRepresentable {
    struct Item {
        let title: String, symbol: String
        let action: () -> Void
    }

    let onDoubleClick: (CGPoint) -> Void
    /// What the menu offers at a place; nothing where there is nothing to say.
    let menu: (CGPoint) -> [Item]

    func makeNSView(context: Context) -> ClickView { ClickView() }

    func updateNSView(_ view: ClickView, context: Context) {
        view.onDoubleClick = onDoubleClick
        view.items = menu
    }
}

final class ClickView: NSView {
    var onDoubleClick: (CGPoint) -> Void = { _ in }
    var items: (CGPoint) -> [ClickCatcher.Item] = { _ in [] }

    override var isFlipped: Bool { true }
    /// Whoever looks at the table may have another window in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onDoubleClick(convert(event.locationInWindow, from: nil)) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let items = items(convert(event.locationInWindow, from: nil))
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

    @objc private func pick(_ entry: NSMenuItem) { (entry.representedObject as? ClickCatcher.Item)?.action() }
}
#endif
