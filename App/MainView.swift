import SwiftUI
import UniformTypeIdentifiers

/// The window has two sides: a page of the manual on the left, and the live picture of the table on the right.
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            if let reader = model.reader {
                GeometryReader { window in
                    let page = reader.pages.pageSize
                    HStack(spacing: 0) {
                        ManualSide(reader: reader)
                            .id(ObjectIdentifier(reader))
                            .overlay {
                                if let job = model.job { ImportCard(job: job) { model.cancelImport() }.transition(.scale(scale: 0.92).combined(with: .opacity)) }
                            }
                            // As high as the window, unless that leaves too little for the camera.
                            .frame(width: (min(window.size.height * page.width / page.height, window.size.width * 0.525)).rounded())
                            // Names of long pieces may reach over the edge.
                            .zIndex(1)
                        CameraSide()
                    }
                }
                // The page is another one, or its pieces have become known.
                .onChange(of: [reader.page, reader.needs?.count ?? -1], initial: true) { model.pageChanged() }
            } else {
                WelcomeView().opacity(model.isStarting ? 0 : 1)
            }
        }
        .ignoresSafeArea()
        .task { await model.openLastManual() }
        #if DEBUG
        .task { if Tour.isWanted { await Tour.run(model) } }
        #endif
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first else { return false }
            model.open(file)
            return true
        }
        .fileImporter(isPresented: $model.isChoosingFile, allowedContentTypes: [.pdf]) { result in
            if case .success(let file) = result { model.open(file) }
        }
        .alert("The manual could not be read", isPresented: Binding { model.problem != nil } set: { if !$0 { model.dismissProblem() } }) {
        } message: { Text(model.problem ?? "") }
    }
}

private struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.pages").font(.system(size: 52, weight: .light)).foregroundStyle(Theme.highlight)
            Text("Open a building manual").font(.title2.weight(.semibold))
            Text("Drop a PDF here, or choose one. LEGO offers the manuals of its sets as free downloads.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 12) {
                Button("Choose PDF…") { model.isChoosingFile = true }.buttonStyle(.glassProminent)
                Link("Find a manual", destination: URL(string: "https://www.lego.com/service/building-instructions")!).buttonStyle(.glass)
            }
            .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
