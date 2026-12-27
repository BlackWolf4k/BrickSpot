import SwiftUI

@main
struct BrickSpotApp: App {
    @State private var model = AppModel()

    #if DEBUG
    init() { Tour.stayInBackground() }
    #endif

    var body: some Scene {
        Window("Manual", id: "manual") {
            #if DEBUG
            if Recorder.isWanted { RecorderView() } else { window }
            #else
            window
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 660)
        .commands { ManualCommands(model: model) }
    }
}

extension BrickSpotApp {
    private var window: some View {
        MainView()
            .environment(model)
            .frame(minWidth: 760, minHeight: 380)
    }
}

struct ManualCommands: Commands {
    let model: AppModel

    /// The manual, when it is in front; page commands do nothing while the camera side covers it.
    private var reader: Reader? { model.target == nil ? model.reader : nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Manual…") { model.isChoosingFile = true }
                .keyboardShortcut("o")
            Button("Read Manual Again") { model.importAgain() }
                .disabled(model.reader == nil || model.job != nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { reader?.zoom(by: 1.5) }
                .keyboardShortcut("+")
                .disabled(reader == nil)
            Button("Zoom Out") { reader?.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
                .disabled(reader == nil)
            Button("Fit to Window") { reader?.zoom(by: 0) }
                .keyboardShortcut("0")
                .disabled(reader == nil)
            Divider()
        }
        CommandMenu("Go") {
            Button("Next Pages") { reader?.turn(by: 1) }
                .keyboardShortcut(.rightArrow)
                .disabled(reader == nil)
            Button("Previous Pages") { reader?.turn(by: -1) }
                .keyboardShortcut(.leftArrow)
                .disabled(reader == nil)
            Divider()
            Button("First Step") { reader?.goToFirstStep() }
                .keyboardShortcut(.upArrow)
                .disabled(reader?.firstBuildPage == nil)
            Button("Parts List") { reader?.goToPartsList() }
                .keyboardShortcut("l")
                .disabled(reader?.partsListPage == nil)
            Divider()
            Button("Back to Manual") { model.backToManual() }
                .keyboardShortcut("[")
                .disabled(model.target == nil)
        }
        CommandMenu("Camera") {
            Button("Look Again") { model.spotter.lookAgain() }
                .keyboardShortcut("r")
                .disabled(model.target == nil)
            Button("Turn the Picture") { model.spotter.turnPicture() }
                .keyboardShortcut("t")
                .disabled(model.target == nil)
            Toggle("Use the Flash When Needed", isOn: Binding { model.spotter.usesFlash } set: { model.spotter.usesFlash = $0 })
        }
    }
}
