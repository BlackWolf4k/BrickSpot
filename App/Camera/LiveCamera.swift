import AVFoundation
import PieceFinder

/// One camera at work: its live picture, single frames to search in, and sharp photos.
nonisolated final class LiveCamera: NSObject, TableFeed, @unchecked Sendable {
    /// A still, as the image file the camera made.
    struct Still: Sendable { let file: Data, width: Int, height: Int }

    let device: AVCaptureDevice
    /// Shows the live picture. It belongs to the camera, because a session must not be changed while it starts.
    let preview: AVCaptureVideoPreviewLayer
    private let session = AVCaptureSession()
    private let frames = AVCaptureVideoDataOutput()
    private let photos = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "brickspot.camera", qos: .userInitiated)
    private let lock = NSLock()
    private var newest: CVPixelBuffer?, newestTime = ContinuousClock.now
    private var waiting: [Int64: CheckedContinuation<Still?, Never>] = [:]
    /// Films along, if somebody wants clips of what happens.
    private var film: Film?, isFilming = false
    #if DEBUG
    private(set) var frameCount = 0
    #endif

    init(device: AVCaptureDevice) throws {
        self.device = device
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
        // The picture must hold still instead of following faces.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
    }

    var layer: CALayer { preview }

    /// The newest picture; nil when none has come in for a while.
    var frame: CVPixelBuffer? { lock.withLock { newestTime.duration(to: .now) < .seconds(1.5) ? newest : nil } }

    var hasFlash: Bool { photos.supportedFlashModes.contains(.on) }

    func start() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                // The lock keeps the session from going back to a smaller picture.
                if let best = bestFormat, (try? device.lockForConfiguration()) != nil {
                    device.activeFormat = best
                    if best.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Capture.framesPerSecond && $0.maxFrameRate >= Capture.framesPerSecond }) {
                        device.activeVideoMinFrameDuration = CMTime(seconds: 1 / Capture.framesPerSecond, preferredTimescale: 60_000)
                    }
                    session.startRunning()
                    device.unlockForConfiguration()
                } else { session.startRunning() }
                if let size = device.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) { photos.maxPhotoDimensions = size }
                done.resume()
            }
        }
    }

    /// The largest picture within the limits of `Capture`, or the smallest one if all are larger; at the lowest frame rate that is enough.
    private var bestFormat: AVCaptureDevice.Format? {
        func size(_ f: AVCaptureDevice.Format) -> (Int, Int) { let s = f.formatDescription.dimensions; return (Int(s.width), Int(s.height)) }
        func rate(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        let all = device.formats.sorted { a, b in
            let (aw, ah) = size(a), (bw, bh) = size(b), n = Capture.framesPerSecond
            return aw * ah != bw * bh ? aw * ah < bw * bh : (rate(a) >= n ? -rate(a) : -.infinity, rate(a)) < (rate(b) >= n ? -rate(b) : -.infinity, rate(b))
        }
        return all.last { size($0).0 <= Capture.width && size($0).1 <= Capture.height } ?? all.first
    }

    func stop() { queue.async { [self] in session.stopRunning(); film?.end(); film = nil } }

    /// Whether to keep the last seconds in memory.
    func film(_ isOn: Bool) { queue.async { [self] in isFilming = isOn; if !isOn { film?.end(); film = nil } } }

    /// The last seconds as a video file; nil unless `film` was called before.
    func clip(seconds: Double) async -> Data? { await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: film?.clip(seconds: seconds)) } } }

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
        if isFilming {
            let rate = 1 / max(1 / 240, device.activeVideoMinFrameDuration.seconds)
            if film == nil { film = Film(width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture), rate: rate) }
            film?.add(sampleBuffer)
        }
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
