#if DEBUG && os(macOS) && !RELEASE
import AVFoundation
import CoreImage
import SwiftUI

/// Shows a camera's live picture and records from it, to test the search with while no camera is connected. Pictures and clips go straight to the
/// `Storage`; only words are written here.
///
/// `BrickSpot -record <folder> [-camera <part of its name>]` does what is written to `<folder>/do.txt`, one command per line:
/// `frame <name>`, `photo <name>`, `flash <name>`, `film <name> <seconds> [flash]` with a photo with flash in the middle, `wide <name>` for one
/// picture from each of an iPhone's two cameras at the same moment, `rest`, `wake`, `quit`.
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
                    await keep(context.pngRepresentation(of: CIImage(cvPixelBuffer: f), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!), "\(name).png")
                case "photo", "flash":
                    await keep(await camera.photo(flash: words[0] == "flash")?.file, "\(name).jpg")
                case "film":
                    let seconds = words.count > 2 ? Double(words[2]) ?? 5 : 5
                    camera.film(true)
                    try? await Task.sleep(for: .seconds(seconds / 2))
                    if words.last == "flash" { await keep(await camera.photo(flash: true)?.file, "\(name)_flash.jpg") }
                    // The last pieces of the film take a moment to be complete.
                    try? await Task.sleep(for: .seconds(seconds / 2 + 2.5))
                    for await film in camera.clip(seconds: seconds) { await keep(film, "\(name).mp4") }
                    camera.film(false)
                case "wide":
                    // Both cameras of an iPhone at the same time; a Mac gets to see the second one as Desk View only.
                    guard let desk = device.companionDeskViewCamera else { say("no second camera"); continue }
                    for f in desk.formats { let s = f.formatDescription.dimensions; say("  desk \(s.width)x\(s.height) rates \(f.videoSupportedFrameRateRanges.map { "\(Int($0.maxFrameRate))" })") }
                    guard let second = try? LiveCamera(device: desk) else { say("cannot open the second camera"); continue }
                    await second.start()
                    for _ in 0..<40 where second.frame == nil { try? await Task.sleep(for: .milliseconds(150)) }
                    try? await Task.sleep(for: .seconds(3))
                    for (f, ending) in [(camera.frame, "main"), (second.frame, "wide")] {
                        guard let f else { say("no picture from \(ending)"); continue }
                        await keep(context.pngRepresentation(of: CIImage(cvPixelBuffer: f), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!), "\(name)_\(ending).png")
                    }
                    second.stop()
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

    private func keep(_ data: Data?, _ name: String) async {
        guard let data else { return say("\(name) failed") }
        guard let depot = Storage.depot else { return say("nowhere to keep \(name)") }
        await depot.keep(data, as: "\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))_\(name)", on: .recordings)
        say("\(name): \(data.count) bytes")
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
        .overlay(alignment: .bottom) { Text(recorder.note).padding(.horizontal, 16).padding(.vertical, 8).glass(in: .capsule).padding() }
        .ignoresSafeArea()
        .task { await recorder.run() }
    }
}
#endif
