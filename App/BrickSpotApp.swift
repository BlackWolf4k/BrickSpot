import SwiftUI

@main
struct BrickSpotApp: App {
    @NSApplicationDelegateAdaptor private var goodbye: Goodbye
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
        SwiftUI.Settings { SettingsView(spotter: model.spotter) }
    }
}

extension BrickSpotApp {
    private var window: some View {
        MainView()
            .environment(model)
            .frame(minWidth: 760, minHeight: 380)
            .onAppear { goodbye.onQuit = { model.spotter.stop() } }
    }
}

struct ManualCommands: Commands {
    let model: AppModel

    private var reader: Reader? { model.reader }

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
            Button("Next Page") { reader?.turn(by: 1) }
                .keyboardShortcut(.rightArrow)
                .disabled(reader == nil)
            Button("Previous Page") { reader?.turn(by: -1) }
                .keyboardShortcut(.leftArrow)
                .disabled(reader == nil)
            Divider()
            Button("First Step") { reader?.goToFirstStep() }
                .keyboardShortcut(.upArrow)
                .disabled(reader?.firstBuildPage == nil)
            Button("Parts List") { reader?.goToPartsList() }
                .keyboardShortcut("l")
                .disabled(reader?.partsListPage == nil)
        }
        CommandMenu("Camera") {
            Button("Look Again") { model.spotter.lookAgain() }
                .keyboardShortcut("r")
                .disabled(model.target == nil)
            Button("Turn the Picture") { model.spotter.camera.turnPicture() }
                .keyboardShortcut("t")
                .disabled(model.spotter.camera.feed == nil)
            Toggle("Use the Flash When Needed", isOn: Binding { model.spotter.usesFlash } set: { model.spotter.usesFlash = $0 })
        }
    }
}
