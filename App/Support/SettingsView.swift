import AVFoundation
#if os(macOS) && !RELEASE
import Depot
#endif
import SwiftUI

/// The settings that ⌘, opens: how the camera works, whether an iPad may be used too, and whether the user helps the search to get better. In the
/// Release, there is only the camera.
struct SettingsView: View {
    @Bindable var spotter: Spotter
    #if os(macOS) && !RELEASE
    let share: WebShare
    #endif

    var body: some View {
        Form {
            CameraSettings(spotter: spotter)
            #if os(macOS) && !RELEASE
            ShareSettings(share: share)
            if Storage.isThere {
                Section {
                    Toggle(isOn: $spotter.isCalibrating) {
                        Text("Calibrate")
                        Text("Double-click a light in the live picture if it is right, or a brick that was missed. Right-click a light if it is wrong. Then save the table, because the search learns most from those.")
                    }
                    .toggleStyle(.checkbox)
                } header: { Text("Help the search to get better") } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("The bricks that you take off the table count as found in any case.")
                        StorageNote()
                    }
                }
            }
            #endif
            #if os(iOS)
            Section {} footer: { Text(Credits.text) }
            #endif
        }
        .formStyle(.grouped)
        #if os(macOS)
        .scrollDisabled(true)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        #endif
    }
}

/// What the chosen camera offers.
private struct CameraSettings: View {
    @Bindable var spotter: Spotter

    /// Below this, small bricks are too few pixels wide.
    private static let smallest = 1200
    private static let rates: [Double] = [15, 24, 30, 60]
    #if RELEASE
    private static let withoutCamera = "Look through a camera to choose what it should do.", end = " Your choice counts until you quit BrickSpot."
    #else
    private static let withoutCamera = "Look through a camera to choose what it should do. The recorded samples always stay as they are.", end = ""
    #endif

    var body: some View {
        let device = spotter.camera.device, wanted = spotter.capture, all = device?.pictureSizes ?? [], large = all.filter { $0.width >= Self.smallest }, sizes = large.isEmpty ? all : large
        // What the camera makes of the wish.
        let size = device?.format(for: wanted)?.size ?? wanted.size, rates = Self.rates.filter { r in device?.takes(r, at: size) ?? false }
        Section {
            Picker("Resolution", selection: Binding { size } set: { spotter.capture.size = $0 }) {
                ForEach(sizes.contains(size) ? sizes : [size] + sizes, id: \.self) { Text(verbatim: "\($0.width) × \($0.height)").tag($0) }
            }
            Picker("Frame rate", selection: Binding { wanted.framesPerSecond } set: { spotter.capture.framesPerSecond = $0 }) {
                ForEach(rates.contains(wanted.framesPerSecond) ? rates : [wanted.framesPerSecond] + rates, id: \.self) { Text("\(Int($0)) per second").tag($0) }
            }
        } header: { Text("Camera") } footer: {
            Text(device == nil ? Self.withoutCamera : "A larger picture tells small bricks apart better. With more frames, changes on the table are noticed sooner, but there is more to do for this \(ThisApp.device)." + Self.end)
        }
        .disabled(device == nil)
    }
}

#if os(macOS) && !RELEASE
/// Where the reports go, and how much room is left there.
private struct StorageNote: View {
    @State private var state: Depot.State?

    var body: some View {
        Text(text)
            .monospacedDigit()
            .task {
                guard let depot = Storage.depot else { return }
                let (states, sink) = AsyncStream.makeStream(of: Depot.State.self)
                await depot.watch { sink.yield($0) }
                // The other computer may have to wake up first.
                await depot.prepare()
                for await s in states { state = s }
            }
    }

    private var text: String {
        guard let depot = Storage.depot else { return "Nothing of it is kept, because this is only a test." }
        let kept = "Reports are kept on your own storage, with pictures and a short clip of the table"
        guard let state else { return kept + "." }
        let waiting = state.waiting == 0 ? "" : state.waiting == 1 ? " One file is waiting." : " \(state.waiting) files are waiting."
        if state.problem != nil { return kept + ". It can't be reached right now." + waiting }
        guard let used = state.used else { return kept + ". Connecting to it…" }
        let part = (Double(used) / 1e9).formatted(.number.precision(.fractionLength(1)))
        return kept + ": \(part) of \(depot.place.gigabytes.formatted()) GB used." + waiting + " When it is full, the oldest make room for new ones. The tables you save stay for good."
    }
}
#endif
