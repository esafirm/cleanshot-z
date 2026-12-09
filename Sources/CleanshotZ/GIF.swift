import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Turns a video into a looping animated GIF.
enum GIFEncoder {
    static let defaultFrameRate = 15.0
    static let defaultMaxDimension: CGFloat = 1000

    /// Samples the video at `frameRate`, scaling so the longer side is at most `maxDimension` pixels.
    static func convert(_ source: URL, to destination: URL, frameRate: Double = defaultFrameRate,
                        maxDimension: CGFloat = defaultMaxDimension, timeRange: CMTimeRange? = nil) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Compressor.Failure.noVideo }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let fullDuration = try await asset.load(.duration)
        let range = timeRange ?? CMTimeRange(start: .zero, duration: fullDuration)
        let seconds = max(range.duration.seconds, 1 / frameRate)
        // ImageIO needs the frame count up front, so frames are sampled on a fixed clock.
        let count = max(1, Int((seconds * frameRate).rounded(.up)))

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw Compressor.Failure.encoding(reader.error?.localizedDescription ?? "") }

        guard let gif = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw Compressor.Failure.encoding("GIF")
        }
        CGImageDestinationSetProperties(gif, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let delay = 1 / frameRate
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ],
        ] as CFDictionary

        let oriented = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let scale = min(1, maxDimension / max(abs(oriented.width), abs(oriented.height), 1))
        let context = CIContext(options: [.cacheIntermediates: false])
        let space = CGColorSpace(name: CGColorSpace.sRGB)!

        func image(from buffer: CMSampleBuffer) -> CGImage? {
            guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return nil }
            var frame = CIImage(cvPixelBuffer: pixels).transformed(by: transform)
            frame = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: -frame.extent.minY))
            if scale < 1 {
                frame = frame.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
            }
            let extent = frame.extent.integral
            return context.createCGImage(frame, from: extent, format: .RGBA8, colorSpace: space)
        }

        var current: CGImage?
        var pending = output.copyNextSampleBuffer()
        for index in 0..<count {
            let target = range.start + CMTime(seconds: Double(index) / frameRate, preferredTimescale: 600)
            // Take the newest decoded frame at or before the target time.
            while let buffer = pending, CMSampleBufferGetPresentationTimeStamp(buffer) <= target {
                if let frame = image(from: buffer) { current = frame }
                pending = output.copyNextSampleBuffer()
            }
            if current == nil, let buffer = pending, let frame = image(from: buffer) { current = frame }
            guard let current else { break }
            CGImageDestinationAddImage(gif, current, frameProperties)
        }
        reader.cancelReading()
        guard CGImageDestinationFinalize(gif) else { throw Compressor.Failure.encoding("GIF") }
    }
}
