import AVFoundation
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Shrinks captures toward a target size. `reduction` is the share of the original size to remove, 0.1 to 0.9.
enum Compressor {
    enum Failure: LocalizedError {
        case unreadable, noVideo, encoding(String)

        var errorDescription: String? {
            switch self {
            case .unreadable: "The capture couldn’t be read."
            case .noVideo: "The recording has no video track."
            case let .encoding(detail): "Encoding failed. \(detail)"
            }
        }
    }

    static func formatSize(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: Images

    /// Re-encodes as JPEG, lowering quality first and then resolution until the result fits the target.
    /// JPEG has no transparency, so transparent pixels become white.
    static func compressImage(_ data: Data, reduction: Double) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let original = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let flat = flatten(original) else { throw Failure.unreadable }
        let target = Double(data.count) * (1 - reduction)
        var image = flat
        var smallest: Data?
        for _ in 0..<4 {
            for quality in stride(from: 0.9, through: 0.35, by: -0.1) {
                guard let jpeg = encodeJPEG(image, quality: quality) else { throw Failure.encoding("JPEG") }
                if smallest.map({ jpeg.count < $0.count }) ?? true { smallest = jpeg }
                if Double(jpeg.count) <= target { return jpeg }
            }
            // Size scales roughly with pixel count, so shrink both sides by the square root of the gap.
            let factor = min(0.9, max(0.4, sqrt(target / Double(smallest?.count ?? data.count))))
            guard let scaled = resize(image, by: factor) else { break }
            image = scaled
        }
        guard let smallest else { throw Failure.encoding("JPEG") }
        return smallest
    }

    private static func flatten(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func resize(_ image: CGImage, by factor: Double) -> CGImage? {
        let width = max(1, Int(Double(image.width) * factor)), height = max(1, Int(Double(image.height) * factor))
        guard width < image.width,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Videos

    /// Bitrate share kept when exporting at half resolution: a quarter of the pixels, with some headroom.
    static let halfResolutionBitrate = 0.35

    struct VideoOptions {
        /// Share of the original bitrate to remove, 0 keeps the quality.
        var reduction = 0.0
        /// Exports at half size, like CleanShot's Retina-to-1x option.
        var halfResolution = false
        var includeAudio = true
        var timeRange: CMTimeRange?
    }

    /// Re-encodes as H.264 MP4 at a bitrate aimed at the target size. Audio tracks (system and microphone)
    /// are mixed into one AAC track. Very low bitrates also lower the resolution so the picture stays readable.
    static func exportVideo(from source: URL, to destination: URL, options: VideoOptions) async throws {
        let reduction = options.reduction
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let audioTracks = options.includeAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        let (naturalSize, transform, frameRate) = try await videoTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let fullDuration = max(0.1, try await asset.load(.duration).seconds)
        let fileSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard fileSize > 0 else { throw Failure.unreadable }

        let audioBitrate = audioTracks.isEmpty ? 0.0 : 96_000
        // Fewer pixels need fewer bits for the same look.
        let sourceBitrate = Double(fileSize) * 8 / fullDuration * (options.halfResolution ? halfResolutionBitrate : 1)
        let videoBitrate = max(200_000, sourceBitrate * (1 - reduction) - audioBitrate)
        let fps = Double(frameRate > 0 ? frameRate : 30)
        var size = options.halfResolution ? CGSize(width: naturalSize.width / 2, height: naturalSize.height / 2) : naturalSize
        let bitsPerPixel = videoBitrate / (size.width * size.height * fps)
        if bitsPerPixel < 0.03 {
            let factor = max(0.35, sqrt(bitsPerPixel / 0.03))
            size = CGSize(width: size.width * factor, height: size.height * factor)
        }
        let width = max(2, Int(size.width) / 2 * 2), height = max(2, Int(size.height) / 2 * 2)

        let reader = try AVAssetReader(asset: asset)
        if let range = options.timeRange { reader.timeRange = range }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(videoBitrate),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(fps),
            ],
        ])
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        var audio: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?
        if !audioTracks.isEmpty {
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
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: Int(audioBitrate),
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audio = (output, input)
        }

        guard reader.startReading() else { throw Failure.encoding(reader.error?.localizedDescription ?? "") }
        guard writer.startWriting() else { throw Failure.encoding(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: options.timeRange?.start ?? .zero)

        async let videoDone: Void = pump(videoOutput, into: videoInput, label: "video")
        if let (output, input) = audio { await pump(output, into: input, label: "audio") }
        await videoDone

        if reader.status == .failed {
            writer.cancelWriting()
            throw Failure.encoding(reader.error?.localizedDescription ?? "")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw Failure.encoding(writer.error?.localizedDescription ?? "")
        }
    }

    /// Copies samples from `output` into `input` until the output runs dry. `progress` gets each sample's time.
    static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String,
                     progress: (@Sendable (CMTime) -> Void)? = nil) async {
        let queue = DispatchQueue(label: "Cleanshot Z compress \(label)")
        // Both are only touched on this serial queue.
        nonisolated(unsafe) let input = input, output = output
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    guard let buffer = output.copyNextSampleBuffer(), input.append(buffer) else {
                        finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    progress?(CMSampleBufferGetPresentationTimeStamp(buffer))
                }
            }
        }
    }
}

extension Binding where Value == Double {
    /// Snaps slider input to 5% steps without drawing a tick for each one.
    var fivePercentSteps: Binding<Double> {
        Binding(get: { wrappedValue }, set: { wrappedValue = ($0 * 20).rounded() / 20 })
    }
}
