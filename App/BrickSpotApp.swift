import SwiftUI

@main
struct BrickSpotApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var goodbye: Goodbye
    #endif
    @State private var model = AppModel()

    #if DEBUG && os(macOS)
    init() { Tour.stayInBackground() }
    #endif

    #if os(macOS)
    static let window = "manual"

    var body: some Scene {
        Window("Manual", id: Self.window) {
            #if DEBUG && !RELEASE
            if Recorder.isWanted { RecorderView() } else { window }
            #else
            window
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 660)
        .commands { ManualCommands(model: model) }
        #if RELEASE
        .restorationBehavior(.disabled)
        #endif
        #if RELEASE
        SwiftUI.Settings { SettingsView(spotter: model.spotter) }.restorationBehavior(.disabled)
        #else
        SwiftUI.Settings { SettingsView(spotter: model.spotter, share: model.share) }
        #endif
    }
    #else
    var body: some Scene {
        WindowGroup { window }.commands { ManualCommands(model: model) }
    }
    #endif
}

extension BrickSpotApp {
    private var window: some View {
        MainView()
            .environment(model)
            #if os(macOS)
            .frame(minWidth: 760, minHeight: 380)
            .onAppear { goodbye.onQuit = { model.spotter.finish() } }
            #else
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .background { HoldWatcher { model.spotter.camera.hold = $0 } }
            // The screen stays on while the camera looks at the table or a manual is read.
            .onChange(of: model.job != nil || model.spotter.camera.state == .live, initial: true) { UIApplication.shared.isIdleTimerDisabled = $1 }
            // "Open in BrickSpot", from another app
            .onOpenURL { model.bring($0) }
            .sheet(isPresented: $model.showsSettings) {
                NavigationStack {
                    SettingsView(spotter: model.spotter)
                        .navigationTitle("Settings")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showsSettings = false } } }
                }
            }
            #endif
    }
}

struct ManualCommands: Commands {
    let model: AppModel

    private var reader: Reader? { model.reader }

    var body: some Commands {
        #if os(macOS)
        CommandGroup(replacing: .appInfo) {
            Button("About BrickSpot") { Credits.showAbout() }
        }
        #endif
        CommandGroup(replacing: .newItem) {
            Button("Open Manual…") { model.isChoosingFile = true }
                .keyboardShortcut("o")
            #if !RELEASE
            Button("Read Manual Again") { model.importAgain() }
                .disabled(model.reader == nil || model.job != nil)
            #endif
        }
        #if os(iOS)
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.showsSettings = true }
                .keyboardShortcut(",")
        }
        #endif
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
