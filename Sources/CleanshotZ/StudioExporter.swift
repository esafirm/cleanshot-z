import AVFoundation
import VideoToolbox

/// Renders a Studio project to an MP4 through the same compositor the editor previews with.
enum StudioExporter {
    /// The size of the exported video or GIF.
    static func renderSize(_ project: StudioProject, video: CGSize) -> CGSize {
        let settings = project.export.format == .gif ? gifVideo(project).export : project.export
        let size = StudioLayout(video: video, background: project.background, box: settings.resolution.box).renderSize
        guard project.export.format == .gif else { return size }
        let scale = min(1, GIFEncoder.defaultMaxDimension / max(size.width, size.height, 1))
        return CGSize(width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
    }

    /// The MP4 a GIF is made from: 720p and 30 fps are plenty for a GIF of at most 1000 pixels and 15 fps.
    static func gifVideo(_ project: StudioProject) -> StudioProject {
        var video = project
        video.export.format = .mp4
        video.export.codec = .h264
        video.export.resolution = .hd
        video.export.fps = 30
        video.export.quality = .high
        return video
    }

    /// Writes the edited video, or a looping GIF without sound, to `destination`. `progress` gets 0 to 1 from a
    /// background queue. Cancelling the task stops the export and removes the partial file.
    @MainActor
    static func export(_ project: StudioProject, assets: StudioAssets, to destination: URL,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard project.export.format == .mp4 else {
            let video = FileManager.default.temporaryDirectory.appendingPathComponent("Studio GIF \(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: video) }
            // Rendering is most of the work. Turning the video into a GIF is the rest.
            try await export(gifVideo(project), assets: assets, to: video) { progress?($0 * 0.8) }
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: destination)
            do {
                try await GIFEncoder.convert(video, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            progress?(1)
            return
        }
        let settings = project.export
        let state = StudioRenderState(project: project, assets: assets, box: settings.resolution.box)
        let (composition, tracks) = try StudioComposition.make(assets, timeline: state.timeline)
        let fps = Double(settings.fps)
        let duration = composition.duration
        let videoComposition = StudioComposition.videoComposition(tracks, duration: duration, state: state, fps: fps)
        let size = state.layout.renderSize

        let audioTracks = composition.tracks(withMediaType: .audio).filter { !$0.segments.isEmpty }
        let writer: AVAssetWriter, videoInput: AVAssetWriterInput, audioInput: AVAssetWriterInput?
        do {
            (writer, videoInput, audioInput) = try startWriter(destination, size: size, settings: settings, audio: !audioTracks.isEmpty,
                                                               hardware: true)
        } catch {
            // Some Macs, and virtual machines, have no hardware encoder for this size or codec.
            (writer, videoInput, audioInput) = try startWriter(destination, size: size, settings: settings, audio: !audioTracks.isEmpty,
                                                               hardware: false)
        }

        let reader = try AVAssetReader(asset: composition)
        let videoTracks = composition.tracks(withMediaType: .video)
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        videoOutput.videoComposition = videoComposition
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        var audio: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?
        if let audioInput {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            audio = (output, audioInput)
        }

        guard reader.startReading() else {
            writer.cancelWriting()
            throw Compressor.Failure.encoding(reader.error?.localizedDescription ?? "")
        }
        writer.startSession(atSourceTime: .zero)

        let total = max(duration.seconds, 0.001)
        nonisolated(unsafe) let unsafeReader = reader
        await withTaskCancellationHandler {
            async let videoDone: Void = Compressor.pump(videoOutput, into: videoInput, label: "studio video") { time in
                progress?(min(1, max(0, time.seconds / total)))
            }
            if let (output, input) = audio { await Compressor.pump(output, into: input, label: "studio audio") }
            await videoDone
        } onCancel: {
            unsafeReader.cancelReading()
        }

        if Task.isCancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw Compressor.Failure.encoding(reader.error?.localizedDescription ?? "")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: destination)
            throw Compressor.Failure.encoding(writer.error?.localizedDescription ?? "")
        }
        progress?(1)
    }

    /// A started writer whose video encodes on the media engine when `hardware` is set. It throws when the system
    /// can't do that for these settings, so the caller can try again in software.
    private static func startWriter(_ url: URL, size: CGSize, settings: StudioExportSettings, audio: Bool,
                                    hardware: Bool) throws -> (AVAssetWriter, AVAssetWriterInput, AVAssetWriterInput?) {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let output = videoSettings(size: size, settings: settings, hardware: hardware)
        guard writer.canApply(outputSettings: output, forMediaType: .video) else {
            throw Compressor.Failure.encoding("These export settings aren’t supported.")
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: output)
        video.expectsMediaDataInRealTime = false
        writer.add(video)
        var sound: AVAssetWriterInput?
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            sound = input
        }
        guard writer.startWriting() else {
            throw Compressor.Failure.encoding(writer.error?.localizedDescription ?? "")
        }
        return (writer, video, sound)
    }

    static func videoSettings(size: CGSize, settings: StudioExportSettings, hardware: Bool) -> [String: Any] {
        let fps = Double(settings.fps)
        // HEVC gets the same look from fewer bits.
        let efficiency = settings.codec == .hevc ? Compressor.hevcEfficiency : 1
        let bitrate = max(1_000_000, size.width * size.height * fps * settings.quality.bitsPerPixel * efficiency)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(bitrate),
            AVVideoExpectedSourceFrameRateKey: Int(fps),
            AVVideoMaxKeyFrameIntervalKey: Int(fps * 2),
        ]
        compression[AVVideoProfileLevelKey] = settings.codec == .hevc
            ? kVTProfileLevel_HEVC_Main_AutoLevel as String
            : AVVideoProfileLevelH264HighAutoLevel
        var output: [String: Any] = [
            AVVideoCodecKey: settings.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
        ]
        if hardware {
            output[AVVideoEncoderSpecificationKey] = [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true,
            ]
        }
        return output
    }
}
