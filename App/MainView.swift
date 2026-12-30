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
                    let halves = Halves(window: window.size, page: reader.pages.pageSize), layout = halves.isTall ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        ManualSide(reader: reader)
                            .id(ObjectIdentifier(reader))
                            #if !RELEASE
                            .overlay {
                                if let job = model.job { ImportCard(job: job) { model.cancelImport() }.transition(.scale(scale: 0.92).combined(with: .opacity)) }
                            }
                            #endif
                            .frame(width: halves.manual.width, height: halves.manual.height)
                            // Names of long pieces may reach over the edge.
                            .zIndex(1)
                        CameraSide()
                    }
                }
            } else {
                WelcomeView().opacity(model.isStarting ? 0 : 1)
            }
        }
        .ignoresSafeArea()
        .task { await model.start() }
        #if DEBUG && os(macOS)
        .task { if Tour.isWanted { await Tour.run(model) } }
        #endif
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first else { return false }
            model.bring(file)
            return true
        }
        .fileImporter(isPresented: $model.isChoosingFile, allowedContentTypes: [.pdf]) { result in
            if case .success(let file) = result { model.bring(file) }
        }
        .alert("The manual could not be read", isPresented: Binding { model.problem != nil } set: { if !$0 { model.dismissProblem() } }) {
        } message: { Text(model.problem ?? "") }
    }
}

/// Divides the window between the manual and the camera.
private struct Halves {
    /// The camera is below the manual instead of beside it.
    let isTall: Bool
    let manual: CGSize

    init(window: CGSize, page: CGSize) {
        isTall = ThisApp.canBeHeldUpright && window.height > window.width
        // As large as the window allows, unless that leaves too little for the camera.
        manual = isTall ? CGSize(width: window.width, height: min(window.width * page.height / page.width + PageSlider.height, window.height * 0.525).rounded())
            : CGSize(width: min(window.height * page.width / page.height, window.width * 0.525).rounded(), height: window.height)
    }
}

private struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    private var hint: String {
        #if RELEASE
        if let lost = model.lost { return "“\(lost)” could not be opened again. Choose it once more, and it opens on the page where you left off." }
        #endif
        return "Drop a PDF here, or choose one. LEGO offers the manuals of its sets as free downloads."
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.pages").font(.system(size: 52, weight: .light)).foregroundStyle(Theme.highlight)
            Text("Open a building manual").font(.title2.weight(.semibold))
            Text(hint)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 12) {
                Button("Choose PDF…") { model.isChoosingFile = true }.glassButton(isProminent: true)
                Link("Find a manual", destination: URL(string: "https://www.lego.com/service/building-instructions")!).glassButton()
            }
            .controlSize(.large)
            #if RELEASE
            Label("Spread the bricks on a white sheet, and put your iPhone 30 to 45 cm above them, looking straight down.", systemImage: "iphone.gen3")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 360)
                .padding(.top, 20)
            #endif
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
