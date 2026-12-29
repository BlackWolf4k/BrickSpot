import AVFoundation
import PieceFinder

/// One camera at work: its live picture, single frames to search in, and sharp photos.
nonisolated final class LiveCamera: NSObject, TableFeed, @unchecked Sendable {
    /// A still, as the image file the camera made.
    struct Still: Sendable { let file: Data, width: Int, height: Int }

    let device: AVCaptureDevice
    private let wanted: Capture
    /// Shows the live picture. It belongs to the camera, because a session must not be changed while it starts.
    let preview: AVCaptureVideoPreviewLayer
    private let session = AVCaptureSession()
    private let frames = AVCaptureVideoDataOutput()
    private let photos = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "brickspot.camera", qos: .userInitiated)
    private let lock = NSLock()
    private var newest: CVPixelBuffer?, newestTime = ContinuousClock.now
    private var waiting: [Int64: CheckedContinuation<Still?, Never>] = [:]
    #if os(macOS) && !RELEASE
    /// Films along, if somebody wants clips of what happens.
    private var film: Film?, isFilming = false
    #endif
    #if DEBUG
    private(set) var frameCount = 0
    #endif

    init(device: AVCaptureDevice, capture: Capture = Capture()) throws {
        self.device = device
        wanted = capture
        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspect
        preview.backgroundColor = CGColor(gray: 0.07, alpha: 1)
        super.init()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.addInput(try AVCaptureDeviceInput(device: device))
        frames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        frames.alwaysDiscardsLateVideoFrames = true
        frames.setSampleBufferDelegate(self, queue: queue)
        for output in [frames, photos] where session.canAddOutput(output) { session.addOutput(output) }
        // Cameras that face people show them as in a mirror, which would put every light on the wrong side.
        for connection in [preview.connection, frames.connection(with: .video), photos.connection(with: .video)].compactMap({ $0 }) where connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        #if os(iOS)
        // Everything gets the picture as the camera takes it, whatever way the iPad is held; only the view turns it.
        for connection in [preview.connection, frames.connection(with: .video), photos.connection(with: .video)].compactMap({ $0 }) where connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        // The colours of bricks are known in sRGB.
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        // The app may share the screen with another one.
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        #endif
        // The picture must hold still instead of following faces.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
    }

    var layer: CALayer { preview }

    /// The newest picture; nil when none has come in for a while.
    var frame: CVPixelBuffer? { lock.withLock { newestTime.duration(to: .now) < .seconds(1.5) ? newest : nil } }

    var hasFlash: Bool { photos.supportedFlashModes.contains(.on) }

    var equivalentFocal: Float? {
        #if os(iOS)
        // From how much the picture shows from left to right. A classic picture measures 43.27 mm across, and in a picture of 4 : 3 that is 5/4 of
        // the width.
        let angle = device.activeFormat.videoFieldOfView
        return angle > 0 ? 43.27 * 0.4 / tan(angle * .pi / 360) : nil
        #else
        return nil
        #endif
    }

    var framesPerSecond: Double {
        let pause = device.activeVideoMinFrameDuration.seconds
        return pause > 0 ? 1 / pause : wanted.framesPerSecond
    }

    func start() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                // The lock keeps the session from going back to a smaller picture.
                if let best = device.format(for: wanted), (try? device.lockForConfiguration()) != nil {
                    device.activeFormat = best
                    #if os(iOS)
                    if best.supportedColorSpaces.contains(.sRGB) { device.activeColorSpace = .sRGB }
                    #endif
                    if best.takes(wanted.framesPerSecond) { device.activeVideoMinFrameDuration = CMTime(seconds: 1 / wanted.framesPerSecond, preferredTimescale: 60_000) }
                    session.startRunning()
                    device.unlockForConfiguration()
                } else { session.startRunning() }
                if let size = device.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) { photos.maxPhotoDimensions = size }
                done.resume()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            session.stopRunning()
            #if os(macOS) && !RELEASE
            film?.end()
            film = nil
            #endif
        }
    }

    #if os(macOS) && !RELEASE
    /// Whether to keep the last seconds in memory.
    func film(_ isOn: Bool) { queue.async { [self] in isFilming = isOn; if !isOn { film?.end(); film = nil } } }

    /// The last seconds as a video file; nothing unless `film` was called before. They are safe as soon as this returns, even if the camera is
    /// switched off next.
    func clip(seconds: Double) -> AsyncStream<Data> {
        let (clips, sink) = AsyncStream.makeStream(of: Data.self)
        queue.async { [self] in
            if let clip = film?.clip(seconds: seconds) { sink.yield(clip) }
            sink.finish()
        }
        return clips
    }
    #endif

    func still(flash: Bool) async -> Photo? { await photo(flash: flash).flatMap { Photo(file: $0.file) } }

    /// A still at the camera's full resolution, lit by the flash if there is one.
    func photo(flash: Bool) async -> Still? {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard session.isRunning, photos.connections.first?.isActive == true else { return done.resume(returning: nil) }
                let settings = AVCapturePhotoSettings()
                settings.maxPhotoDimensions = photos.maxPhotoDimensions
                if photos.supportedFlashModes.contains(flash ? .on : .off) { settings.flashMode = flash ? .on : .off }
                lock.withLock { waiting[settings.uniqueID] = done }
                photos.capturePhoto(with: settings, delegate: self)
            }
        }
    }
}

nonisolated extension LiveCamera: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let picture = sampleBuffer.imageBuffer else { return }
        lock.withLock { newest = picture; newestTime = .now }
        #if os(macOS) && !RELEASE
        if isFilming {
            let rate = 1 / max(1 / 240, device.activeVideoMinFrameDuration.seconds)
            if film == nil { film = Film(width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture), rate: rate) }
            film?.add(sampleBuffer)
        }
        #endif
        #if DEBUG
        lock.withLock { frameCount += 1 }
        #endif
    }
}

nonisolated extension LiveCamera: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        let size = photo.resolvedSettings.photoDimensions, file = error == nil ? photo.fileDataRepresentation() : nil
        lock.withLock { waiting.removeValue(forKey: photo.resolvedSettings.uniqueID) }?.resume(returning: file.map { Still(file: $0, width: Int(size.width), height: Int(size.height)) })
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: (any Error)?) {
        lock.withLock { waiting.removeValue(forKey: settings.uniqueID) }?.resume(returning: nil)
    }
}

nonisolated extension AVCaptureDevice {
    /// The largest picture within the limits, or the smallest one if all are larger; with the format that takes just enough frames.
    func format(for wanted: Capture) -> Format? {
        let sizes = pictureSizes, size = sizes.first { $0.width <= wanted.size.width && $0.height <= wanted.size.height } ?? sizes.last
        let all = plainFormats.filter { $0.size == size }.sorted { $0.mostFrames < $1.mostFrames }
        return all.first { $0.takes(wanted.framesPerSecond) } ?? all.last
    }

    /// The sizes that its live picture can have, the largest first.
    var pictureSizes: [PictureSize] { Set(plainFormats.map(\.size)).sorted { ($0.width * $0.height, $0.width) > ($1.width * $1.height, $1.width) } }

    /// Whether it can take so many frames a second with a picture of that size.
    func takes(_ framesPerSecond: Double, at size: PictureSize) -> Bool { plainFormats.contains { $0.size == size && $0.takes(framesPerSecond) } }

    /// The formats with 8 bits for each colour. An iPad also has some for films with more, whose colours would have to be translated.
    private var plainFormats: [Format] {
        #if os(macOS)
        return formats
        #else
        let plain = formats.filter { [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange].contains($0.formatDescription.mediaSubType.rawValue) }
        return plain.isEmpty ? formats : plain
        #endif
    }
}

nonisolated extension AVCaptureDevice.Format {
    var size: PictureSize { let s = formatDescription.dimensions; return PictureSize(width: Int(s.width), height: Int(s.height)) }
    fileprivate var mostFrames: Double { videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
    fileprivate func takes(_ framesPerSecond: Double) -> Bool { videoSupportedFrameRateRanges.contains { $0.minFrameRate <= framesPerSecond && $0.maxFrameRate >= framesPerSecond } }
}
