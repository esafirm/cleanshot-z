import AVFoundation
import ScreenCaptureKit

/// What a recording includes besides the picture. Chosen before recording.
struct RecordingOptions {
    var systemAudio = false
    var microphone = false
    var showsCursor = true
    var showsClicks = false
    /// Leaves notification banners out of display recordings.
    var hidesNotifications = false
    /// Studio Mode: 60 fps without the cursor or clicks, which Studio draws itself, and with the time of each
    /// segment's first frame so logged events can be lined up with the video.
    var studio = false
}

/// One continuous stretch of recording: a stream writing one file. Pausing ends a segment and
/// resuming starts the next, because ScreenCaptureKit's recording output can't pause.
@MainActor
private final class RecordingSegment: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    let url: URL
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var started: CheckedContinuation<Void, Error>?
    private var finished: CheckedContinuation<Void, Never>?
    private var finishError: Error?
    private var didFinish = false
    private var isStopping = false
    private var tap: FirstFrameTap?
    /// The stream ended without being asked, for example from the system's sharing control in the menu bar.
    var onInterrupted: ((Error?) -> Void)?

    init(url: URL) { self.url = url }

    /// Host clock time of the first frame, when `start` was asked to note it.
    var firstFrameTime: Double? { tap?.time }

    func start(filter: SCContentFilter, config: SCStreamConfiguration, notesFirstFrame: Bool = false) async throws {
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.outputFileType = .mp4
        settings.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addRecordingOutput(output)
        if notesFirstFrame {
            let tap = FirstFrameTap()
            try stream.addStreamOutput(tap, type: .screen, sampleHandlerQueue: FirstFrameTap.queue)
            self.tap = tap
        }
        self.stream = stream
        // The system stop control can release its reference before delivering the final callback.
        self.output = output
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            started = continuation
            Task {
                do { try await stream.startCapture() } catch { self.resumeStart(error) }
            }
        }
    }

    /// Ends the segment and waits for its file to be finalized.
    func stop() async throws {
        if !didFinish {
            isStopping = true
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                finished = continuation
                Task {
                    // The system can stop a stream while its file is still being finalized, so errors here
                    // are only fatal if the file never finishes.
                    try? await stream?.stopCapture()
                    try? await Task.sleep(for: .seconds(5))
                    self.complete(nil)
                }
            }
        }
        stream = nil
        output = nil
        if let finishError { throw finishError }
    }

    private func resumeStart(_ error: Error?) {
        guard let started else { return }
        self.started = nil
        if let error { started.resume(throwing: error) } else { started.resume() }
    }

    private func complete(_ error: Error?) {
        resumeStart(error ?? CaptureError.emptyRecording)
        guard !didFinish else { return }
        didFinish = true
        finishError = error
        if let finished {
            self.finished = nil
            finished.resume()
        } else if !isStopping {
            onInterrupted?(error)
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.resumeStart(nil) }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.complete(nil) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in self.complete(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let code = (error as NSError).code
        // A user or system stop still finishes the file, which reports through the recording output.
        if code == SCStreamError.Code.userStopped.rawValue || code == SCStreamError.Code.systemStoppedStream.rawValue {
            return
        }
        Task { @MainActor in self.complete(error) }
    }
}

/// Notes the presentation time of the first complete frame a stream delivers. ScreenCaptureKit stamps frames
/// with the host clock, which is also what `NSEvent.timestamp` and `CACurrentMediaTime()` use.
private final class FirstFrameTap: NSObject, SCStreamOutput, @unchecked Sendable {
    static let queue = DispatchQueue(label: "Studio first frame", qos: .userInitiated)
    private let lock = NSLock()
    private var first: Double?

    var time: Double? { lock.withLock { first } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, lock.withLock({ first == nil }), sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
              as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        lock.withLock { if first == nil { first = time } }
    }
}

/// A screen recording that can pause, restart and be discarded, like CleanShot's recording controls.
/// Segments are written to a temporary folder and joined into `url` when the recording stops.
@MainActor
final class Recording {
    enum Phase { case starting, recording, paused, stopping }

    let url: URL
    private let source: CaptureSource
    private let options: RecordingOptions
    private let folder: URL
    /// Where footage goes when it can't be saved to `url`.
    private let recoveryFolder: URL
    private var segments: [URL] = []
    private var current: RecordingSegment?
    private var pendingStop: Task<Void, Never>?
    private var accumulated: Duration = .zero
    private var segmentStart: ContinuousClock.Instant?
    private var stopRequested = false
    private var finished = false
    /// First frame times of the segments, for Studio recordings.
    private var firstFrames: [URL: Double] = [:]
    /// Where each segment sits on the host clock, set just before a Studio recording finishes.
    private(set) var clock = StudioClock(segments: [])
    /// True once any footage exists, so a resume shows the timer rather than "Starting…".
    private(set) var hasRecorded = false
    private(set) var phase: Phase = .starting
    var onChange: (() -> Void)?
    /// Delivers the saved file, a failure, or nil when the recording was deleted. A failure is a
    /// `RecordingSaveError` when footage was kept in the recovery folder.
    var onFinish: ((Result<URL, Error>?) -> Void)?

    init(url: URL, source: CaptureSource, options: RecordingOptions, recoveryFolder: URL = RecordingRecovery.defaultFolder) {
        self.url = url
        self.recoveryFolder = recoveryFolder
        self.source = source
        self.options = options
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Recording \(UUID().uuidString)", isDirectory: true)
    }

    /// Recorded time, without paused stretches.
    var elapsed: Duration {
        accumulated + (segmentStart.map { $0.duration(to: .now) } ?? .zero)
    }

    func start() async {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            finish(.failure(error))
            return
        }
        await beginSegment()
    }

    private func beginSegment() async {
        phase = .starting
        onChange?()
        let segment = RecordingSegment(url: folder.appendingPathComponent("Segment \(segments.count + 1).mp4"))
        segment.onInterrupted = { [weak self, weak segment] error in
            if let segment, let time = segment.firstFrameTime { self?.firstFrames[segment.url] = time }
            self?.interrupted(error)
        }
        current = segment
        do {
            let (filter, config) = try await ScreenCapture.configuration(for: source, hidingNotifications: options.hidesNotifications)
            config.showsCursor = options.showsCursor && !options.studio
            config.showMouseClicks = options.showsCursor && options.showsClicks && !options.studio
            config.capturesAudio = options.systemAudio
            config.captureMicrophone = options.microphone
            config.excludesCurrentProcessAudio = true
            config.minimumFrameInterval = CMTime(value: 1, timescale: options.studio ? 60 : 30)
            let scale = min(1, 3840 / Double(max(config.width, config.height)))
            config.width = max(2, Int(Double(config.width) * scale) / 2 * 2)
            config.height = max(2, Int(Double(config.height) * scale) / 2 * 2)
            try await segment.start(filter: filter, config: config, notesFirstFrame: options.studio)
        } catch {
            if current === segment { finish(.failure(error)) }
            return
        }
        // Deleted, restarted or stopped while the stream was starting.
        guard current === segment, phase == .starting, !finished else {
            try? await segment.stop()
            return
        }
        segments.append(segment.url)
        segmentStart = .now
        hasRecorded = true
        phase = .recording
        if stopRequested { stop() } else { onChange?() }
    }

    private func endSegmentClock() {
        if let segmentStart { accumulated += segmentStart.duration(to: .now) }
        segmentStart = nil
    }

    /// Ends the running segment in the background. The next segment waits for it.
    private func stopCurrent() {
        guard let segment = current else { return }
        current = nil
        let previous = pendingStop
        pendingStop = Task {
            await previous?.value
            try? await segment.stop()
            if let time = segment.firstFrameTime { self.firstFrames[segment.url] = time }
        }
    }

    func pause() {
        guard phase == .recording else { return }
        endSegmentClock()
        stopCurrent()
        phase = .paused
        onChange?()
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .starting
        onChange?()
        Task {
            await pendingStop?.value
            guard phase == .starting, !finished else { return }
            await beginSegment()
        }
    }

    /// Throws away what was recorded so far and starts again.
    func restart() {
        guard phase == .recording || phase == .paused else { return }
        stopCurrent()
        accumulated = .zero
        segmentStart = nil
        let discarded = segments
        segments = []
        hasRecorded = false
        phase = .starting
        onChange?()
        Task {
            await pendingStop?.value
            for file in discarded { try? FileManager.default.removeItem(at: file) }
            guard phase == .starting, !finished else { return }
            await beginSegment()
        }
    }

    /// Stops and saves.
    func stop() {
        switch phase {
        case .stopping: return
        case .starting:
            // Finish once the stream is up. A paused recording that is resuming can stop right away.
            if segments.isEmpty || current != nil {
                stopRequested = true
                return
            }
        case .recording, .paused: break
        }
        endSegmentClock()
        stopCurrent()
        phase = .stopping
        onChange?()
        Task {
            await pendingStop?.value
            if options.studio { clock = await Self.clock(for: segments, firstFrames: firstFrames) }
            do { try await finish(.success(Self.join(segments, into: url))) } catch { finish(.failure(error)) }
        }
    }

    /// The segments `join` keeps, in order, with their first frame times and file lengths.
    private static func clock(for segments: [URL], firstFrames: [URL: Double]) async -> StudioClock {
        var result: [StudioClock.Segment] = []
        for url in segments where ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 {
            let duration = await (try? AVURLAsset(url: url).load(.duration).seconds) ?? 0
            result.append(.init(hostStart: firstFrames[url] ?? .nan, duration: duration.isFinite ? duration : 0))
        }
        return StudioClock(segments: result)
    }

    /// Stops and deletes everything recorded.
    func discard() {
        guard phase != .stopping else { return }
        endSegmentClock()
        stopCurrent()
        phase = .stopping
        onChange?()
        Task {
            await pendingStop?.value
            finish(nil)
        }
    }

    private func interrupted(_ error: Error?) {
        current = nil
        if let error {
            finish(.failure(error))
        } else {
            stop()
        }
    }

    /// Joins recorded segments into one MP4 without re-encoding. Empty segments are skipped.
    static func join(_ segments: [URL], into url: URL) async throws -> URL {
        let files = FileManager.default
        let parts = segments.filter { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
        guard !parts.isEmpty else { throw CaptureError.emptyRecording }
        if parts.count == 1 {
            try files.moveItem(at: parts[0], to: url)
            return url
        }
        let composition = AVMutableComposition()
        var tracks: [String: AVMutableCompositionTrack] = [:]
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            let duration = try await asset.load(.duration)
            for type in [AVMediaType.video, .audio] {
                for (index, track) in try await asset.loadTracks(withMediaType: type).enumerated() {
                    let key = "\(type.rawValue) \(index)"
                    guard let target = tracks[key] ?? composition.addMutableTrack(
                        withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid
                    ) else { continue }
                    if tracks[key] == nil, type == .video {
                        target.preferredTransform = try await track.load(.preferredTransform)
                    }
                    tracks[key] = target
                    let range = try await track.load(.timeRange)
                    try target.insertTimeRange(range, of: track, at: cursor + range.start)
                }
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CaptureError.emptyRecording
        }
        try await export.export(to: url, as: .mp4)
        return url
    }

    private func finish(_ result: Result<URL, Error>?) {
        guard !finished else { return }
        finished = true
        current = nil
        segmentStart = nil
        let finish = onFinish
        onFinish = nil
        guard case let .failure(error) = result, !segments.isEmpty else {
            try? FileManager.default.removeItem(at: folder)
            finish?(result)
            return
        }
        // The temporary folder holds the only copy of what was recorded, so it is moved somewhere lasting
        // before the folder goes, for example when the drive the recording was saving to was unplugged.
        let parts = segments, folder = folder, recoveryFolder = recoveryFolder
        let name = url.deletingPathExtension().lastPathComponent
        Task {
            await pendingStop?.value
            let kept = await RecordingRecovery.keep(parts, named: name, in: recoveryFolder)
            try? FileManager.default.removeItem(at: folder)
            finish?(.failure(kept.map { RecordingSaveError(underlying: error, recovered: $0) } ?? error))
        }
    }
}

/// A recording that couldn't be saved where it belonged. Its footage was moved to `recovered` instead.
struct RecordingSaveError: LocalizedError {
    let underlying: Error
    /// The kept video, or a folder of its parts when they couldn't be joined.
    let recovered: URL

    var errorDescription: String? { underlying.localizedDescription }
}

/// Keeps footage that would otherwise be lost when saving a recording or its GIF fails.
enum RecordingRecovery {
    nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cleanshot Z", isDirectory: true)
            .appendingPathComponent("Recovered Recordings", isDirectory: true)
    }

    /// Joins `parts` into one video named `name` inside `folder`. If they can't be joined, the parts are
    /// moved into a subfolder as they are. Returns what was kept, or nil when there was no footage.
    static func keep(_ parts: [URL], named name: String, in folder: URL = defaultFolder) async -> URL? {
        let files = FileManager.default
        let parts = parts.filter { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
        guard !parts.isEmpty, (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        if let video = try? await Recording.join(parts, into: available(name, extension: "mp4", in: folder)) {
            return video
        }
        let subfolder = available(name, extension: "", in: folder)
        guard (try? files.createDirectory(at: subfolder, withIntermediateDirectories: true)) != nil else { return nil }
        var kept = false
        for (index, part) in parts.enumerated() {
            let target = subfolder.appendingPathComponent("Part \(index + 1).\(part.pathExtension)")
            if (try? files.moveItem(at: part, to: target)) != nil { kept = true }
        }
        return kept ? subfolder : nil
    }

    /// `name` in `folder`, numbered when that name is taken.
    private static func available(_ name: String, extension ext: String, in folder: URL) -> URL {
        func url(_ base: String) -> URL {
            folder.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)", isDirectory: ext.isEmpty)
        }
        var candidate = url(name), number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url("\(name) \(number)")
            number += 1
        }
        return candidate
    }
}
