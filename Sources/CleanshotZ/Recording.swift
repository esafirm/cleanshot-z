import AVFoundation
import ScreenCaptureKit

/// What a recording includes besides the picture. Chosen in the picker before recording.
struct RecordingOptions {
    var systemAudio = false
    var microphone = false
    var showsCursor = true
    var showsClicks = false
}

@MainActor
final class Recording: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    enum Phase { case starting, recording, stopping }

    let url: URL
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var stopRequested = false
    private(set) var phase: Phase = .starting
    private(set) var startedAt: ContinuousClock.Instant?
    var onChange: (() -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?

    init(url: URL) { self.url = url }

    func start(_ source: CaptureSource, options: RecordingOptions) async {
        do {
            let (filter, config) = try await ScreenCapture.configuration(for: source)
            config.showsCursor = options.showsCursor
            config.showMouseClicks = options.showsCursor && options.showsClicks
            config.capturesAudio = options.systemAudio
            config.captureMicrophone = options.microphone
            config.excludesCurrentProcessAudio = true
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)

            let scale = min(1, 3840 / Double(max(config.width, config.height)))
            config.width = max(2, Int(Double(config.width) * scale) / 2 * 2)
            config.height = max(2, Int(Double(config.height) * scale) / 2 * 2)

            let settings = SCRecordingOutputConfiguration()
            settings.outputURL = url
            settings.outputFileType = .mp4
            settings.videoCodecType = .h264
            let output = SCRecordingOutput(configuration: settings, delegate: self)
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addRecordingOutput(output)
            self.stream = stream
            // The system stop control can release its reference before delivering the final callback.
            self.output = output
            try await stream.startCapture()
        } catch {
            finish(.failure(error))
        }
    }

    func stop() {
        guard phase != .stopping else { return }
        if phase == .starting {
            stopRequested = true
            return
        }
        guard let stream else { return }
        phase = .stopping
        onChange?()
        Task {
            do {
                try await stream.stopCapture()
            } catch {
                // The system can stop a stream while its file is still being finalized.
                if (error as NSError).code != SCStreamError.Code.attemptToStopStreamState.rawValue {
                    finish(.failure(error))
                }
            }
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard onFinish != nil else { return }
            startedAt = .now
            phase = .recording
            if stopRequested { stop() } else { onChange?() }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
                finish(.success(url))
            } else {
                finish(.failure(CaptureError.emptyRecording))
            }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in finish(.failure(error)) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let code = (error as NSError).code
        if code == SCStreamError.Code.userStopped.rawValue || code == SCStreamError.Code.systemStoppedStream.rawValue {
            return
        }
        Task { @MainActor in finish(.failure(error)) }
    }

    private func finish(_ result: Result<URL, Error>) {
        let finish = onFinish
        onFinish = nil
        if let stream, phase != .stopping {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        output = nil
        finish?(result)
    }
}
