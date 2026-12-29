#if os(macOS) && !RELEASE
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Lets an iPad in, and tells how it gets here.
struct ShareSettings: View {
    @Bindable var share: WebShare
    @State private var hasCopied = false

    var body: some View {
        Section {
            Toggle(isOn: $share.isOn) {
                Text("Use BrickSpot on an iPad")
                Text("The iPad shows the manual and the live picture in its browser, to use with your fingers. Nothing has to be installed there. The camera and the search stay on this Mac.")
            }
            .toggleStyle(.checkbox)
            switch share.state {
            case .off: EmptyView()
            case .starting: ProgressView().controlSize(.small)
            case .failed(let problem): Label("That did not work: \(problem)", systemImage: "exclamationmark.triangle")
            case .on:
                HStack(alignment: .top, spacing: 16) {
                    if let code = Self.picture(of: share.link) {
                        Image(decorative: code, scale: 1).interpolation(.none).resizable().frame(width: 132, height: 132).padding(8).background(.white, in: .rect(cornerRadius: 10))
                            .accessibilityElement().accessibilityLabel("QR code that opens BrickSpot on an iPad")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Point the iPad’s camera at this code and open the link. In Safari, Share and then Add to Home Screen gives it an icon of its own.").fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(hasCopied ? "Copied" : "Copy Link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(share.link.absoluteString, forType: .string)
                                hasCopied = true
                            }
                            Button("New Code") { share.renewCode(); hasCopied = false }.help("Whoever has used the old code has to scan the new one")
                        }
                        Text(share.guestCount == 0 ? "Nobody is connected." : share.guestCount == 1 ? "One device is connected." : "\(share.guestCount) devices are connected.").foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("iPad") } footer: {
            Text("The iPad has to be in the same Wi-Fi, and BrickSpot’s window open on this Mac, which stays awake as long as it is used that way. Only those who have the code get in. Inside your own network, the pictures are sent without encryption.")
        }
    }

    private static func picture(of link: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
#endif
