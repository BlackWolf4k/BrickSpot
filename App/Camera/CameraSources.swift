import AVFoundation
import SwiftUI

/// A camera that can look at the table, or the recorded samples of one.
struct CameraSource: Identifiable, Hashable {
    enum Kind { case iPhone, iPad, connected, builtIn, samples }

    let id: String
    let name: String
    let kind: Kind

    static let samples = CameraSource(id: "samples", name: "Recorded samples", kind: .samples)

    var symbol: String {
        switch kind {
        case .iPhone: "iphone.gen3"
        case .iPad: "ipad.landscape"
        case .connected: "web.camera"
        case .builtIn: "macbook"
        case .samples: "photo.stack"
        }
    }

    /// One line to help choosing.
    var hint: String {
        switch kind {
        case .iPhone, .iPad: "Best choice: a sharp picture, and a flash"
        case .connected: "Works if it looks straight down at the table"
        case .builtIn: "Looks at you rather than at the table"
        case .samples: "Pictures of bricks, to try it without a camera"
        }
    }
}

/// The cameras that are there right now, and the one the user looks through, which is remembered. The Release does not ask if there is an iPhone.
@Observable
final class CameraSources {
    private(set) var all: [CameraSource] = []
    private(set) var chosen: CameraSource?
    /// Called when cameras come or go.
    @ObservationIgnored var onChange: () -> Void = {}

    private static let idKey = "Camera", nameKey = "CameraName"
    #if os(macOS)
    private static let types: [AVCaptureDevice.DeviceType] = [.continuityCamera, .external, .builtInWideAngleCamera]
    #else
    private static let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
    #endif
    @ObservationIgnored private var discovery: AVCaptureDevice.DiscoverySession?
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    private let hasSamples = !ProjectFolder.places("Samples").allSatisfy { ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).isEmpty }

    /// Whether the user has ever said which camera to use.
    var isDecided: Bool { Settings.value(Self.idKey) as String? != nil }
    /// Name of the remembered camera, also while it is not connected.
    var rememberedName: String { Settings.value(Self.nameKey) ?? "Your camera" }

    /// Starts looking for cameras; an iPhone takes a moment to show up.
    func open() {
        guard discovery == nil else { return refresh() }
        discovery = AVCaptureDevice.DiscoverySession(deviceTypes: Self.types, mediaType: .video, position: .unspecified)
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            watchers.append(Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: name).map({ _ in }) {
                    self?.refresh()
                    self?.onChange()
                }
            })
        }
        refresh()
    }

    func choose(_ source: CameraSource) {
        Settings.set(source.id, for: Self.idKey)
        Settings.set(source.name, for: Self.nameKey)
        chosen = source
    }

    #if RELEASE && DEBUG
    var hasPhone = Settings.argument("phone") != nil { didSet { refresh(); onChange() } }
    #endif

    func device(for source: CameraSource) -> AVCaptureDevice? { discovery?.devices.first { $0.uniqueID == source.id } }

    private func refresh() {
        #if os(macOS)
        // The desk view is computed from the edge of a wide lens, too blurry to tell small parts apart.
        let devices = (discovery?.devices ?? []).filter { $0.deviceType != .deskViewCamera && !$0.localizedName.contains("Desk View") }
        all = devices.map { d in CameraSource(id: d.uniqueID, name: d.localizedName, kind: d.isContinuityCamera ? .iPhone : d.deviceType == .builtInWideAngleCamera ? .builtIn : .connected) }
        #else
        // The camera above the screen looks at people.
        let devices = (discovery?.devices ?? []).filter { $0.position != .front }
        all = devices.map { d in d.deviceType == .builtInWideAngleCamera ? CameraSource(id: d.uniqueID, name: "This iPad", kind: .iPad) : CameraSource(id: d.uniqueID, name: d.localizedName, kind: .connected) }
        #endif
        let order: [CameraSource.Kind] = [.iPhone, .iPad, .connected, .builtIn]
        all.sort { (order.firstIndex(of: $0.kind)!, $0.name) < (order.firstIndex(of: $1.kind)!, $1.name) }
        if hasSamples { all.append(.samples) }
        #if RELEASE
        #if DEBUG
        // With `-phone samples`, scripts find out what happens when an iPhone shows up.
        if hasPhone { all.insert(CameraSource(id: CameraSource.samples.id, name: "iPhone", kind: .iPhone), at: 0); all.removeAll { $0.kind == .samples } }
        #endif
        // With several of them, only the user knows which one is above the table.
        let phones = all.filter { $0.kind == .iPhone }
        if !isDecided, phones.count == 1 { choose(phones[0]) }
        #endif
        // The same iPhone may come back under another number.
        let id: String? = Settings.value(Self.idKey), name: String? = Settings.value(Self.nameKey)
        chosen = all.first { $0.id == id } ?? all.first { $0.name == name }
    }
}
