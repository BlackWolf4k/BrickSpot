import SwiftUI

/// Asks which camera to use, the first time.
struct SourceChooser: View {
    let spotter: Spotter

    var body: some View {
        let sources = spotter.camera.sources
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Which camera looks at your bricks?").font(.title.weight(.semibold))
                #if RELEASE
                Text(sources.all.contains { $0.kind == .iPhone } ? "You can switch at any time at the top right." : "As soon as your iPhone shows up, it is used by itself.").foregroundStyle(.secondary)
                #else
                Text("It is remembered. You can switch at any time at the top right.").foregroundStyle(.secondary)
                #endif
            }
            VStack(spacing: 10) {
                ForEach(sources.all) { source in
                    Button { spotter.choose(source) } label: {
                        HStack(spacing: 16) {
                            Image(systemName: source.symbol).font(.title).foregroundStyle(Theme.highlight).frame(width: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name).font(.headline)
                                Text(source.hint).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 13)
                        .contentShape(.rect)
                    }
                    .buttonStyle(ChoiceButtonStyle())
                }
            }
            #if os(macOS)
            if !sources.all.contains(where: { $0.kind == .iPhone }) {
                Label("Your iPhone shows up here when it is nearby, with Wi-Fi and Bluetooth on, and signed in to the same Apple Account.", systemImage: "iphone.gen3.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            #else
            Label("Hold or mount the iPad about 30 cm above the bricks, so that its camera looks straight down at them. A camera on a USB-C cable shows up here too.", systemImage: "ipad.landscape.and.arrow.forward")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .padding(24)
    }
}

private struct ChoiceButtonStyle: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .multilineTextAlignment(.leading)
            .background(.white.opacity(configuration.isPressed ? 0.2 : isOver ? 0.14 : 0.08), in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(isOver ? Theme.highlight : .white.opacity(0.12), lineWidth: isOver ? 2 : 1) }
            .animation(.easeOut(duration: 0.12), value: isOver)
            .onHover { isOver = $0 }
    }
}

/// Switches to another camera, which is then remembered, and holds the few settings of the picture.
struct SourceMenu: View {
    @Bindable var spotter: Spotter
    var hasName = true

    var body: some View {
        let camera = spotter.camera
        Menu {
            Section("Look through") {
                ForEach(camera.sources.all) { source in
                    Toggle(isOn: Binding { source == camera.sources.chosen } set: { _ in spotter.choose(source) }) { Label(source.name, systemImage: source.symbol) }
                }
            }
            Section {
                Button { spotter.lookAgain() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                Button { camera.turnPicture() } label: { Label("Turn the Picture", systemImage: "rotate.right") }
                if camera.feed?.hasFlash == true { Toggle(isOn: $spotter.usesFlash) { Label("Use the Flash When Needed", systemImage: "bolt.fill") } }
            }
        } label: {
            let name = camera.sources.chosen?.name ?? "Choose a camera", symbol = camera.sources.chosen?.symbol ?? "camera"
            Group { if hasName { Label(name, systemImage: symbol) } else { Image(systemName: symbol).accessibilityLabel(name) } }
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
        .menuStyle(.button)
        .glassButton()
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("Switch the camera")
    }
}

/// Leafs through the recorded samples.
struct SampleSwitch: View {
    let spotter: Spotter
    let number: Int, count: Int

    var body: some View {
        HStack(spacing: 12) {
            Button { spotter.showSample(-1) } label: { Image(systemName: "chevron.left").roomForFingers() }.accessibilityLabel("Previous sample")
            ViewThatFits(in: .horizontal) {
                Text("Sample \(number) of \(count)")
                Text("\(number) / \(count)")
                Text("\(number)")
            }
            .monospacedDigit()
            .lineLimit(1)
            .layoutPriority(1)
            Button { spotter.showSample(1) } label: { Image(systemName: "chevron.right").roomForFingers() }.accessibilityLabel("Next sample")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
    }
}
