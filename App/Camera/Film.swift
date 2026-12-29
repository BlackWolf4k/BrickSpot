#if os(macOS) && !RELEASE
import AVFoundation
import UniformTypeIdentifiers

/// Films the table into memory. The last seconds are always there, so a clip can begin before anybody knows that it is worth keeping.
nonisolated final class Film: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    /// A few seconds of film, ready to be put behind others in a file.
    private struct Piece { let data: Data, start: CMTime, end: CMTime }

    /// A film is made of pieces of this length, and so many seconds of it stay in memory.
    private static let pieceLength = 1.0, memory = 20.0

    private let writer: AVAssetWriter, input: AVAssetWriterInput
    private let lock = NSLock()
    private var head = Data(), pieces: [Piece] = [], isOn = false

    /// `rate` is how many pictures a second come in.
    init?(width: Int, height: Int, rate: Double) {
        writer = AVAssetWriter(contentType: .mpeg4Movie)
        // Small parts have fine edges: about a tenth of a bit for every pixel, which is a lot for a table where little moves.
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(Double(width * height) * rate * 0.1), AVVideoExpectedSourceFrameRateKey: Int(rate.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: Self.pieceLength],
        ])
        super.init()
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        // Written in pieces that this object gets, instead of into a file.
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: Self.pieceLength, preferredTimescale: 600)
        writer.delegate = self
    }

    /// The next picture. They have to come from one thread.
    func add(_ picture: CMSampleBuffer) {
        if !isOn {
            isOn = true
            writer.initialSegmentStartTime = picture.presentationTimeStamp
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: picture.presentationTimeStamp)
        }
        if writer.status == .writing, input.isReadyForMoreMediaData { input.append(picture) }
    }

    func end() { if writer.status == .writing { writer.cancelWriting() } }

    /// The last seconds as a file, as far as they are complete. It lags about two pieces behind.
    func clip(seconds: Double) -> Data? {
        let (head, pieces) = lock.withLock { (head, self.pieces) }
        guard let end = pieces.last?.end, !head.isEmpty else { return nil }
        let some = pieces.drop { ($0.start + CMTime(seconds: seconds, preferredTimescale: 600)) < end }
        guard let first = some.first.flatMap({ Self.startTime($0.data) }) else { return nil }
        // Every piece says how long after the camera went on it begins. In a clip, the first one begins at once.
        return some.reduce(into: head) { $0.append(Self.earlier($1.data, by: first)) }
    }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType, segmentReport: AVAssetSegmentReport?) {
        lock.withLock {
            guard segmentType == .separable, let track = segmentReport?.trackReports.first else { head = data; return }
            let start = track.earliestPresentationTimeStamp, end = start + track.duration
            pieces.removeAll { ($0.end + CMTime(seconds: Self.memory, preferredTimescale: 600)) < end }
            pieces.append(Piece(data: data, start: start, end: end))
        }
    }

    // MARK: Times in a piece

    /// Where the time stands at which a piece begins: in the box `moof/traf/tfdt`, as a number of 4 or 8 bytes.
    private static func timeField(_ d: Data) -> Range<Int>? {
        var range = d.startIndex..<d.endIndex
        search: for name in ["moof", "traf", "tfdt"] {
            var i = range.lowerBound
            while i + 8 <= range.upperBound {
                let length = d[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
                guard length >= 8, i + length <= range.upperBound else { return nil }
                if d[i + 4..<i + 8].elementsEqual(name.utf8) { range = i + 8..<i + length; continue search }
                i += length
            }
            return nil
        }
        // The first byte is the version, three more are not used.
        let size = d[range.lowerBound] == 1 ? 8 : 4
        return range.count >= 4 + size ? range.lowerBound + 4..<range.lowerBound + 4 + size : nil
    }

    private static func startTime(_ d: Data) -> UInt64? { timeField(d).map { d[$0].reduce(0) { $0 << 8 | UInt64($1) } } }

    private static func earlier(_ d: Data, by time: UInt64) -> Data {
        guard let field = timeField(d), let start = startTime(d), start >= time else { return d }
        var new = d
        for (k, i) in field.reversed().enumerated() { new[i] = UInt8(truncatingIfNeeded: (start - time) >> (8 * UInt64(k))) }
        return new
    }
}
#endif
