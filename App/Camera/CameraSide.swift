import ManualKit
import SwiftUI

/// The right side of the window: the live picture of the table with the piece lit up that the manual points at, and below it what there is to say
/// about it.
struct CameraSide: View {
    @Environment(AppModel.self) private var model
    @State private var zoom = Zoom()

    var body: some View {
        let spotter = model.spotter, camera = spotter.camera
        GeometryReader { side in
            if camera.state == .choosing { SourceChooser(spotter: spotter).frame(width: side.size.width, height: side.size.height) } else {
                let plan = Plan(side: side.size, shape: camera.turns % 2 == 0 ? camera.proportion : 1 / camera.proportion)
                let layout = plan.isBeside ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                VStack(spacing: 0) {
                    // In a narrow window, the camera has to do without its name.
                    ViewThatFits(in: .horizontal) {
                        CameraBar(spotter: spotter, hasName: true, zoom: $zoom)
                        CameraBar(spotter: spotter, hasName: false, zoom: $zoom)
                    }
                    .frame(width: plan.width, height: Plan.bar)
                    layout {
                        TablePicture(spotter: spotter, zoom: $zoom).frame(width: plan.picture.width, height: plan.picture.height)
                        TableCard(targets: model.pointed.isEmpty ? [model.target].compactMap { $0 } : model.pointed, isPicked: model.pointed.isEmpty, isBeside: plan.isBeside, size: plan.card)
                            .frame(width: plan.card.width, height: plan.card.height, alignment: .topLeading)
                    }
                    .frame(maxHeight: .infinity)
                }
                .padding(.horizontal, Plan.margin)
            }
        }
        .background(Color(white: 0.07))
        .environment(\.colorScheme, .dark)
        // Another picture starts as a whole.
        .onChange(of: camera.turns) { zoom = Zoom() }
        .onChange(of: camera.sources.chosen) { zoom = Zoom() }
    }
}

/// What there is to see and to choose above the live picture.
private struct CameraBar: View {
    let spotter: Spotter, hasName: Bool
    @Binding var zoom: Zoom

    var body: some View {
        HStack {
            #if os(iOS)
            ManualMenu()
            #endif
            if let sample = spotter.camera.sample { SampleSwitch(spotter: spotter, number: sample.number, count: sample.count) }
            #if os(macOS) && !RELEASE
            if spotter.camera.state == .live { HeightLabel(spotter: spotter) }
            #endif
            Spacer()
            if zoom.isOn { WholeButton(zoom: $zoom) }
            #if os(macOS) && !RELEASE
            if spotter.isCalibrating { SaveButton(spotter: spotter) }
            #endif
            SourceMenu(spotter: spotter, hasName: hasName)
        }
    }
}

/// Divides the camera's side of the window. Nothing lies on the live picture, because it could hide the piece: the buttons have a bar of their
/// own above it, and the card goes below or beside it, wherever that leaves the picture larger.
private struct Plan {
    static let margin: CGFloat = 12, bar: CGFloat = ThisApp.hasWindowFrame ? 46 : 62
    let isBeside: Bool
    let width: CGFloat, picture: CGSize, card: CGSize

    /// `shape` is the width of the picture for a height of 1.
    init(side: CGSize, shape: CGFloat) {
        let room = CGSize(width: side.width - 2 * Self.margin, height: side.height - Self.bar)
        func fit(_ w: CGFloat, _ h: CGFloat) -> CGSize { let h = max(40, min(h, w / shape)); return CGSize(width: h * shape, height: h) }
        let below = fit(room.width, room.height - 124), beside = fit(room.width - 240, room.height - Self.margin)
        isBeside = beside.height > below.height
        width = room.width
        picture = isBeside ? beside : below
        card = isBeside ? CGSize(width: room.width - picture.width, height: picture.height) : CGSize(width: room.width, height: min(210, room.height - picture.height))
    }
}

/// The live picture with the lights on it. While calibrating, double-clicks tell the search how it did: on a light that it is right, and on any
/// other piece that it was missed. A light that is wrong has a menu to say so.
private struct TablePicture: View {
    let spotter: Spotter
    @Binding var zoom: Zoom

    var body: some View {
        let camera = spotter.camera
        GeometryReader { room in
            let turned = TurnedPicture(turns: camera.turns, size: room.size, zoom: zoom)
            ZStack {
                Color.black
                if let feed = camera.feed {
                    LivePreview(layer: feed.layer, turns: camera.turns, zoom: zoom)
                    LightsView(lights: spotter.lights, picture: turned, isSearching: camera.state == .live && spotter.phase.isSearching)
                    #if os(macOS) && RELEASE
                    PictureMouse(zoom: $zoom)
                    #elseif os(macOS)
                    PictureMouse(zoom: $zoom) { if spotter.isCalibrating { spotter.report(at: turned.share(at: $0)) } } menu: { point in
                        guard spotter.isCalibrating, let light = spotter.light(at: turned.share(at: point)) else { return [] }
                        return [PictureMouse.Item(title: "Right Piece", symbol: "checkmark") { spotter.report(at: light.middle) }, PictureMouse.Item(title: "Wrong Piece", symbol: "xmark") { spotter.reject(light) }]
                    }
                    #endif
                }
                CameraNotice(spotter: spotter)
            }
            #if os(macOS) && !RELEASE
            .overlay { if let note = spotter.note { NoteBubble(note: note, place: turned.point(at: note.place), room: room.size) { spotter.withdrawReport() }.id(note).transition(.scale(scale: 0.8).combined(with: .opacity)) } }
            .animation(.bouncy(duration: 0.3), value: spotter.note)
            #endif
        }
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live picture of the table")
    }
}

/// Goes back from an enlarged part to the whole table.
private struct WholeButton: View {
    @Binding var zoom: Zoom

    var body: some View {
        Button { zoom = Zoom() } label: {
            Label("\(zoom.scale, format: .number.precision(.fractionLength(1)))×", systemImage: "arrow.down.right.and.arrow.up.left")
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
        .glassButton()
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("Shows the whole table again")
    }
}

#if os(macOS) && !RELEASE
/// How high the camera is above the table, as it was measured last.
private struct HeightLabel: View {
    let spotter: Spotter

    var body: some View {
        let stand = spotter.camera.stand, isMeasuring = spotter.phase == .measuring
        HStack(spacing: 6) {
            Image(systemName: "ruler")
            if isMeasuring { Text("Measuring…") } else if let c = stand?.camera {
                // A tenth of a millimetre would only be noise.
                Text((stand?.isSure == true ? "" : "about ") + (c.distance / 10).formatted(.number.precision(.fractionLength(1))) + " cm")
            } else { Text("Unknown height") }
        }
        .foregroundStyle(isMeasuring || stand?.isSure != true ? .secondary : .primary)
        .monospacedDigit()
        .fixedSize()
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Height of the camera")
        .help("How high the camera is above the table. BrickSpot compares the bricks in the live picture with their real size: when the camera starts, whenever the picture has moved, and after a photo with flash.")
    }
}

/// Keeps the table with everything that is marked on it. It is only there while calibrating.
private struct SaveButton: View {
    let spotter: Spotter

    var body: some View {
        // Marks that are not saved yet should catch the eye.
        if spotter.canSave, spotter.markCount > 0 { button.glassButton(isProminent: true).tint(Theme.highlight) } else { button.glassButton() }
    }

    private var button: some View {
        Button { spotter.save() } label: {
            HStack(spacing: 6) {
                switch spotter.saving {
                case .no:
                    Image(systemName: "square.and.arrow.down")
                    ViewThatFits(in: .horizontal) {
                        if spotter.markCount > 0 { Text(spotter.markCount == 1 ? "Save 1 Mark" : "Save \(spotter.markCount) Marks") }
                        Text("Save")
                        // In the narrowest window, the symbol has to do.
                        Color.clear.frame(width: 0, height: 0)
                    }
                case .underway:
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                case .late:
                    Image(systemName: "clock")
                    ViewThatFits(in: .horizontal) {
                        Text("Waiting for the Storage…")
                        Text("Waiting…")
                    }
                case .done:
                    Image(systemName: "checkmark")
                    Text("Saved")
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
        }
        .accessibilityLabel("Save")
        .buttonBorderShape(.capsule)
        .keyboardShortcut("s")
        // Good news should not look greyed out.
        .disabled(!spotter.canSave && spotter.saving != .done)
        .help(help)
    }

    private var help: String {
        switch spotter.saving {
        case .no, .underway: "Keeps this picture with every brick you marked as right, missed or wrong. The search learns most from these."
        case .late: "The storage can't be reached right now. The table is sent as soon as it is back."
        case .done: "This table is on your storage. After more marks, you can save it again."
        }
    }
}

#endif

/// Takes the place of the live picture while there is none, and says why.
private struct CameraNotice: View {
    let spotter: Spotter

    var body: some View {
        let camera = spotter.camera
        VStack(spacing: 14) {
            if let words = spotter.cameraWords {
                if words.kind == .busy { ProgressView() } else { Image(systemName: words.symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary) }
                Text(words.text).foregroundStyle(words.kind == .busy ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
            }
            switch camera.state {
            case .missing:
                Button("Try Again") { spotter.wake() }.glassButton()
                ForEach(camera.sources.all.filter { $0 != camera.sources.chosen }) { source in
                    Button { spotter.choose(source) } label: { Label(source.name, systemImage: source.symbol) }.linkButton()
                }
            case .refused:
                #if os(macOS)
                Link("Open System Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                #else
                Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                #endif
            case .resting: Button("Wake It Up") { spotter.wake() }.glassButton(isProminent: true)
            case .choosing, .waking, .live: EmptyView()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
        .padding(20)
    }
}

#if os(macOS) && !RELEASE
/// Says that a report was noted, next to the place it is about.
private struct NoteBubble: View {
    let note: Spotter.Note
    let place: CGPoint, room: CGSize
    let withdraw: () -> Void

    var body: some View {
        let isAbove = place.y > 90
        HStack(spacing: 10) {
            switch note.kind {
            case .missed: Label("Noted as missed", systemImage: "flag.fill")
            case .wrong: Label("Noted as wrong", systemImage: "xmark")
            default: Label("Noted as right", systemImage: "checkmark")
            }
            Button("Undo", action: withdraw).linkButton().foregroundStyle(Theme.highlight)
        }
        .fontWeight(.medium)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glass(in: .capsule)
        .fixedSize()
        .frame(width: 0, height: 0, alignment: isAbove ? .bottom : .top)
        .position(x: min(max(place.x, 120), room.width - 120), y: isAbove ? place.y - 34 : place.y + 34)
    }
}
#endif
