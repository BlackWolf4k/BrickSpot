import SwiftUI

/// Whose work the app builds on. It brings the parts library along but not the README, so it says so itself: in "About BrickSpot" on a Mac, and at the
/// end of the settings on an iPad.
enum Credits {
    static let text = (try? AttributedString(markdown: """
        The shapes of the parts are the [LDraw Parts Library](https://library.ldraw.org) by its authors, under [CC BY 4.0](http://creativecommons.org/licenses/by/4.0/), \
        some files under [CC BY 2.0](http://creativecommons.org/licenses/by/2.0/). BrickSpot adds the dents under the studs. The numbers of the parts come from \
        [Rebrickable](https://rebrickable.com).

        LEGO® is a trademark of the LEGO Group, which does not sponsor, authorise or endorse BrickSpot.
        """, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString()

    #if os(macOS)
    static func showAbout() {
        let credits = NSMutableAttributedString(text), centred = NSMutableParagraphStyle()
        centred.alignment = .center
        credits.addAttributes([.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centred], range: NSRange(location: 0, length: credits.length))
        #if RELEASE
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        #else
        // The two versions look much the same.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: "\(Bundle.main.infoDictionary?["CFBundleVersion"] ?? "?"), Debug"])
        #endif
    }
    #endif
}
