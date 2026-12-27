#if DEBUG
import AVFoundation
import CoreImage
import SwiftUI

/// Shows a camera's live picture and saves samples from it, which the search is tested with while no camera is connected.
///
/// `BrickSpot -record <folder> [-camera <part of its name>]` then does what is written to `<folder>/do.txt`, one command per line:
/// `frame <name>`, `photo <name>`, `flash <name>`, `rest`, `wake`, `quit`.
@Observable
final class Recorder {
    static var isWanted: Bool { Settings.argument("record") != nil }

    private(set) var camera: LiveCamera?
    private(set) var note = "Connecting to the camera…"
    private let folder = URL(fileURLWithPath: Settings.argument("record") ?? "/dev/null")
    private let context = CIContext()

    func run() async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard await AVCaptureDevice.requestAccess(for: .video) else { return say("camera not allowed") }
        let wanted = Settings.argument("camera")?.lowercased()
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera, .external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
        guard let device = devices.first(where: { wanted.map($0.localizedName.lowercased().contains) ?? $0.isContinuityCamera }), let camera = try? LiveCamera(device: device) else { return say("no such camera") }
        self.camera = camera
        await camera.start()
        say("opened \(device.localizedName)")
        for f in device.formats { let s = f.formatDescription.dimensions; say("  \(s.width)x\(s.height) photos \(f.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" }) rates \(f.videoSupportedFrameRateRanges.map { "\(Int($0.maxFrameRate))" })") }
        note = "Aim the camera at the bricks, straight down from about 30 cm."
        let orders = folder.appending(path: "do.txt")
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            guard let text = try? String(contentsOf: orders, encoding: .utf8), text.hasSuffix("\n") else { continue }
            try? FileManager.default.removeItem(at: orders)
            for line in text.split(separator: "\n") {
                let words = line.split(separator: " ").map(String.init), name = words.count > 1 ? words[1] : "sample"
                switch words.first {
                case "frame":
                    guard let f = camera.frame else { say("no picture yet"); continue }
                    try? context.writePNGRepresentation(of: CIImage(cvPixelBuffer: f), to: folder.appending(path: "\(name).png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                case "photo", "flash":
                    let photo = await camera.photo(flash: words[0] == "flash")
                    try? photo?.file.write(to: folder.appending(path: "\(name).jpg"))
                    if photo == nil { say("photo failed") }
                case "rest": camera.stop()
                case "wake":
                    await camera.start()
                    try? await Task.sleep(for: .seconds(2))
                case "quit":
                    camera.stop()
                    say("bye")
                    NSApp.terminate(nil)
                default: say("unknown: \(line)")
                }
                say("did \(line)")
            }
        }
    }

    private func say(_ s: String) {
        note = s
        let line = Data((s + "\n").utf8), file = folder.appending(path: "log.txt")
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(line) } else { try? line.write(to: file) }
    }
}

struct RecorderView: View {
    @State private var recorder = Recorder()

    var body: some View {
        ZStack {
            Color.black
            if let camera = recorder.camera { LivePreview(layer: camera.preview) }
        }
        .overlay(alignment: .bottom) { Text(recorder.note).padding(.horizontal, 16).padding(.vertical, 8).glassEffect().padding() }
        .ignoresSafeArea()
        .task { await recorder.run() }
    }
}
#endif
