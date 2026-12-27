import ManualKit
import SwiftUI

/// The other side of the window: the live picture of the table, with the picked piece lit up.
struct CameraSide: View {
    let target: PieceTarget
    @Environment(AppModel.self) private var model
    @State private var hasArrived = false

    var body: some View {
        let spotter = model.spotter
        GeometryReader { window in
            // Nothing lies on the picture, because it could hide the piece: the buttons have a strip of their own above it, and the card goes
            // beside or below it, wherever that leaves the picture larger.
            let margin: CGFloat = 10, strip: CGFloat = 66, small: CGFloat = 132, height = window.size.height - strip - margin
            let shape = spotter.turns % 2 == 0 ? spotter.proportion : 1 / spotter.proportion
            let isBeside = min(height, (window.size.width - 270 - margin) / shape) >= min(height - small, (window.size.width - 2 * margin) / shape)
            let layout = isBeside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if isBeside {
                    PieceCard(target: target, isSmall: false, pictureHeight: min(150, window.size.height * 0.23 - 16))
                        .frame(width: min(340, max(270, window.size.width - margin - height * shape)))
                }
                Group {
                    if spotter.phase == .choosing { SourceChooser(spotter: spotter) } else { TablePicture(spotter: spotter) }
                }
                .padding(.leading, isBeside ? 0 : margin)
                .padding(.trailing, margin)
                .padding(.bottom, isBeside ? margin : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !isBeside { PieceCard(target: target, isSmall: true, pictureHeight: 64).frame(height: small) }
            }
            .padding(.top, strip)
        }
        .background(Color(white: 0.07))
        .overlay(alignment: .top) {
            Button { model.backToManual() } label: { Label("Manual", systemImage: "book.fill") }
                .buttonStyle(BubbleButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help("Back to the manual (Esc)")
                .padding(.top, 14)
                .scaleEffect(hasArrived ? 1 : 0.6)
                .opacity(hasArrived ? 1 : 0)
        }
        .overlay(alignment: .topTrailing) { if spotter.phase != .choosing { SourceMenu(spotter: spotter).padding(14) } }
        .onAppear { withAnimation(.bouncy(duration: 0.4).delay(0.08)) { hasArrived = true } }
        .environment(\.colorScheme, .dark)
    }
}

/// The live picture as large as it fits, with the lights on it. Double-clicks tell the search how it did: on a light that it is right, and on
/// any other piece that it was missed. A light that is wrong has a menu to say so.
private struct TablePicture: View {
    let spotter: Spotter

    var body: some View {
        GeometryReader { room in
            let turned = TurnedPicture(turns: spotter.turns, size: room.size)
            ZStack {
                if let feed = spotter.feed {
                    LivePreview(layer: feed.layer, turns: spotter.turns)
                    LightsView(lights: spotter.lights, picture: turned, isSearching: spotter.phase.isSearching)
                    ClickCatcher { spotter.report(at: turned.share(at: $0)) } menu: { point in
                        guard let light = spotter.light(at: turned.share(at: point)) else { return [] }
                        return [ClickCatcher.Item(title: "Right Piece", symbol: "checkmark") { spotter.report(at: light.middle) }, ClickCatcher.Item(title: "Wrong Piece", symbol: "xmark") { spotter.reject(light) }]
                    }
                }
            }
            .overlay { if let note = spotter.note { NoteBubble(note: note, place: turned.point(at: note.place), room: room.size) { spotter.withdrawReport() }.id(note).transition(.scale(scale: 0.8).combined(with: .opacity)) } }
            .animation(.bouncy(duration: 0.3), value: spotter.note)
        }
        .aspectRatio(spotter.turns % 2 == 0 ? spotter.proportion : 1 / spotter.proportion, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityElement()
        .accessibilityLabel("Live picture of the table")
    }
}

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
            Button("Undo", action: withdraw).buttonStyle(.link).foregroundStyle(Theme.highlight)
        }
        .fontWeight(.medium)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
        .frame(width: 0, height: 0, alignment: isAbove ? .bottom : .top)
        .position(x: min(max(place.x, 120), room.width - 120), y: isAbove ? place.y - 34 : place.y + 34)
    }
}

/// What is being looked for, and how it is going.
private struct PieceCard: View {
    let target: PieceTarget
    let isSmall: Bool
    let pictureHeight: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        if isSmall {
            HStack(alignment: .top, spacing: 14) {
                HighlightedPart(element: target.element, outline: target.outline, room: CGSize(width: 90, height: pictureHeight), margin: 14)
                VStack(alignment: .leading, spacing: 4) {
                    title(.headline)
                    status.padding(.top, 2)
                    samples
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HighlightedPart(element: target.element, outline: target.outline, room: CGSize(width: 172, height: pictureHeight), margin: 26)
                VStack(alignment: .leading, spacing: 4) { title(.title2.weight(.semibold)) }
                Divider()
                status
                Spacer(minLength: 0)
                samples
            }
            .padding(.leading, 28)
            .padding(.trailing, 14)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func title(_ font: Font) -> some View {
        Text(target.element.name).font(font).fixedSize(horizontal: false, vertical: true)
        Text(need).foregroundStyle(.secondary).monospacedDigit()
        // Parts boxes and the parts list leave no doubt.
        if target.hit.identity != nil { Button("Not this piece?") { model.correctTarget() }.buttonStyle(.link) }
    }

    private var need: String {
        let total = target.element.quantity == 1 ? "1 in the box" : "\(target.element.quantity) in the box"
        guard let step = target.step, let n = target.quantityInStep else { return "Element \(target.element.number) · \(total)" }
        return "Step \(step) needs \(n) · \(total)"
    }

    @ViewBuilder private var samples: some View {
        if let sample = model.spotter.sample { SampleSwitch(spotter: model.spotter, number: sample.number, count: sample.count) }
    }

    private var status: some View {
        SearchStatus(spotter: model.spotter, needed: target.quantityInStep ?? 1, elements: model.reader?.pointer?.index.elements ?? [])
    }
}

/// Says in a sentence or two what the camera sees of the piece.
private struct SearchStatus: View {
    let spotter: Spotter
    let needed: Int
    let elements: [ManualIndex.Element]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch spotter.phase {
            case .choosing: EmptyView()
            case .waking: busy("Waking up the camera…")
            case .measuring: busy("Working out where the camera stands. This is only needed the first time.")
            case .flashing: busy(spotter.lights.isEmpty ? "Taking a closer look with the flash…" : "Looking for more with the flash…")
            case .looking: busy(spotter.lights.isEmpty && spotter.takenCount == 0 ? "Looking for it…" : "Looking again…")
            case .dark: note("eye.slash", "Too dark to see anything. Is the lens covered?")
            case .empty: note("questionmark.square.dashed", "No bricks in sight. Spread some on a white surface, with the camera about 30 cm above it and pointing straight down.")
            case .blind: note("shippingbox", "The part library is missing. BrickSpot has to stay in the folder that also holds “Library”.")
            case .missing: missing
            case .refused:
                note("lock", "macOS keeps the camera from BrickSpot. You can allow it in System Settings, under Privacy & Security.")
                Link("Open System Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
            case .done: result
            }
        }
        .animation(.snappy, value: spotter.phase)
        .animation(.snappy, value: spotter.lights)
    }

    private func busy(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            ProgressView().controlSize(.small).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
    }

    private func note(_ symbol: String, _ text: String, isGood: Bool = false) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(isGood ? Theme.highlight : .secondary) }
            .fontWeight(isGood ? .semibold : .regular)
    }

    @ViewBuilder private var missing: some View {
        note("iphone.slash", "\(spotter.sources.rememberedName) isn't connected. Keep the iPhone nearby, with Wi-Fi and Bluetooth on. The picture appears by itself.")
        Button("Try Again") { spotter.startOver() }
        ForEach(spotter.sources.all.filter { $0 != spotter.sources.chosen }) { source in
            Button { spotter.choose(source) } label: { Label(source.name, systemImage: source.symbol) }.buttonStyle(.link)
        }
    }

    @ViewBuilder private var result: some View {
        let lit = spotter.lights.filter { $0.state != .taken }, sure = lit.count(where: \.isSure), left = needed - spotter.takenCount
        if !spotter.isKnown {
            note("cube.transparent", "The part library doesn't have this shape, so it can't be lit up. Compare with the picture above.")
        } else if left <= 0 {
            note("checkmark.circle.fill", needed == 1 ? "Got it!" : "Got all \(needed)!", isGood: true)
            Button("Wrong piece?") { spotter.rejectTaken() }.buttonStyle(.link).help("Notes that the light was wrong, and looks again")
        } else if sure > 0 {
            note("scope", sure == 1 ? "Here it is!" : sure == 2 ? "Here are two!" : "\(sure) of them are lit up!", isGood: true)
            if sure != left {
                let more = lit.count - sure, rest = more == 0 ? "The rest may be hidden under other pieces." : more == 1 ? "The dashed one could be another." : "The dashed ones could be more of them."
                Text(sure > left ? "Take any \(left == 1 ? "one" : "\(left)")." : "You need \(left). \(rest)").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else if !lit.isEmpty {
            note("questionmark.circle", lit.count == 1 ? "This could be it. Pick it up and compare." : "It could be one of these. Pick them up and compare.")
            let rivals = lit.flatMap(\.rivals).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3).compactMap { id in elements.first { $0.id == id } }
            if !rivals.isEmpty {
                Text(rivals.count == 1 ? "From this side it looks just like:" : "From this side it looks just like these:").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ForEach(rivals) { e in
                        PartImage(element: e).frame(width: 58, height: 44).padding(8).background(Theme.paper, in: .rect(cornerRadius: 12)).help(e.name)
                    }
                }
            }
        } else {
            note("eye", "Not in sight. It may be hidden under other pieces or outside the picture. Spread the pieces a little, and the search starts again.")
        }
        if spotter.isKnown, left > 0 {
            Text(lit.isEmpty ? "Can you see it? Double-click it, and BrickSpot notes what it missed." : "Double-click a light if it is right, or right-click it if it is wrong. Double-click any brick that was missed.")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Asks which camera to use, the first time.
private struct SourceChooser: View {
    let spotter: Spotter

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Which camera looks at your bricks?").font(.title.weight(.semibold))
                Text("It is remembered. You can switch at any time at the top right.").foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                ForEach(spotter.sources.all) { source in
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
            .frame(width: 440)
            if !spotter.sources.all.contains(where: { $0.kind == .iPhone }) {
                Label("Your iPhone shows up here when it is nearby, with Wi-Fi and Bluetooth on, and signed in to the same Apple Account.", systemImage: "iphone.gen3.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 440, alignment: .leading)
            }
        }
        .multilineTextAlignment(.center)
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
private struct SourceMenu: View {
    @Bindable var spotter: Spotter

    var body: some View {
        Menu {
            Section("Look through") {
                ForEach(spotter.sources.all) { source in
                    Toggle(isOn: Binding { source == spotter.sources.chosen } set: { _ in spotter.choose(source) }) { Label(source.name, systemImage: source.symbol) }
                }
            }
            Section {
                Button { spotter.lookAgain() } label: { Label("Look Again", systemImage: "arrow.clockwise") }
                Button { spotter.turnPicture() } label: { Label("Turn the Picture", systemImage: "rotate.right") }
                if spotter.feed?.hasFlash == true { Toggle(isOn: $spotter.usesFlash) { Label("Use the Flash When Needed", systemImage: "bolt.fill") } }
            }
        } label: {
            Label(spotter.sources.chosen?.name ?? "Choose a camera", systemImage: spotter.sources.chosen?.symbol ?? "camera")
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("Switch the camera")
    }
}

/// Leafs through the recorded samples.
private struct SampleSwitch: View {
    let spotter: Spotter
    let number: Int, count: Int

    var body: some View {
        HStack(spacing: 12) {
            Button { spotter.showSample(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: []).accessibilityLabel("Previous sample")
            Text("Sample \(number) of \(count)").monospacedDigit()
            Button { spotter.showSample(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: []).accessibilityLabel("Next sample")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }
}

/// A glossy, coloured bubble that stands out on any live picture.
struct BubbleButtonStyle: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .background {
                Capsule()
                    .fill(LinearGradient(colors: [Theme.highlight.mix(with: .white, by: 0.45), Theme.highlight], startPoint: .top, endPoint: .bottom))
                    .overlay { Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5) }
                    .shadow(color: Theme.highlight.opacity(0.55), radius: isOver ? 18 : 12, y: 3)
            }
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed ? 0.95 : isOver ? 1.05 : 1)
            .animation(.snappy(duration: 0.18), value: isOver)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
            .onHover { isOver = $0 }
    }
}

/// A part as drawn in the manual, with the same glow it gets in the live picture.
struct HighlightedPart: View {
    let element: ManualIndex.Element
    let outline: CGPath
    let room: CGSize
    let margin: CGFloat

    var body: some View {
        if let image = NSImage(data: element.picture), let pixels = image.representations.first {
            // The artwork is small; beyond this it only gets blurry.
            let w = CGFloat(pixels.pixelsWide), h = CGFloat(pixels.pixelsHigh), k = min(1.6, room.width / w, room.height / h)
            ManualImage(image: image)
                .frame(width: w * k, height: h * k)
                .overlay {
                    UnitOutline(path: outline).fill(Theme.highlight.opacity(0.18))
                    UnitOutline(path: outline).stroke(Theme.highlight.mix(with: .white, by: 0.35), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                        .shadow(color: Theme.highlight, radius: margin / 3)
                }
                .padding(margin)
                .background(Theme.paper, in: .rect(cornerRadius: margin * 0.9))
                .accessibilityElement()
                .accessibilityLabel(element.name)
        }
    }
}
