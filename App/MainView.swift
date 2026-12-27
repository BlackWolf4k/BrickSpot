import SwiftUI
import UniformTypeIdentifiers

/// The window has two sides: the manual, and the camera view that opens over it.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        @Bindable var model = model
        ZStack {
            if let reader = model.reader {
                ManualSide(reader: reader).id(ObjectIdentifier(reader))
            } else {
                WelcomeView().opacity(model.isStarting ? 0 : 1)
            }
            if let job = model.job {
                ImportCard(job: job) { model.cancelImport() }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
            if let target = model.target {
                CameraSide(target: target)
                    .transition(reducesMotion ? AnyTransition.opacity : AnyTransition(IrisTransition(origin: model.origin)))
                    .zIndex(1)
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

/// Opens like a lens from the piece that was clicked, and closes back onto it.
private struct IrisTransition: Transition {
    let origin: UnitPoint

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.mask { Iris(origin: origin, opening: phase.isIdentity ? 1 : 0) }
    }
}

private struct Iris: Shape {
    let origin: UnitPoint
    var opening: Double

    nonisolated var animatableData: Double {
        get { opening }
        set { opening = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.minX + origin.x * rect.width, y: rect.minY + origin.y * rect.height)
        let r = hypot(max(c.x - rect.minX, rect.maxX - c.x), max(c.y - rect.minY, rect.maxY - c.y)) * opening
        return Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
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
