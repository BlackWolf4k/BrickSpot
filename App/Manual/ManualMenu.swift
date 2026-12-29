#if os(iOS)
import SwiftUI

/// What a Mac has in its menu bar, for fingers.
struct ManualMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Section {
                Button { model.isChoosingFile = true } label: { Label("Open Manual…", systemImage: "folder") }
                Button { model.importAgain() } label: { Label("Read Manual Again", systemImage: "arrow.trianglehead.2.clockwise") }.disabled(model.reader == nil || model.job != nil)
            }
            Section("Go to") {
                Button { model.reader?.goToFirstStep() } label: { Label("First Step", systemImage: "1.circle") }.disabled(model.reader?.firstBuildPage == nil)
                Button { model.reader?.goToPartsList() } label: { Label("Parts List", systemImage: "list.bullet") }.disabled(model.reader?.partsListPage == nil)
            }
            Button { model.showsSettings = true } label: { Label("Settings…", systemImage: "gearshape") }
        } label: {
            Label("Manual", systemImage: "book.pages").labelStyle(.iconOnly).padding(.vertical, 2)
        }
        .glassButton()
        .buttonBorderShape(.capsule)
    }
}
#endif
