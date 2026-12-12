import AVFoundation
import ImageIO
import XCTest
@testable import CleanshotZ

final class CompressionTests: XCTestCase {
    /// Noise doesn't compress well, so it gives a large PNG to shrink.
    private func noisyPNG(width: Int = 400, height: Int = 300) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        var generator = SystemRandomNumberGenerator()
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                context.setFillColor(CGColor(red: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator),
                                             blue: .random(in: 0...1, using: &generator), alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        return try CaptureResult(XCTUnwrap(context.makeImage())).data
    }

    func testImageCompressionReachesTargetAsJPEG() throws {
        let png = try noisyPNG()
        let jpeg = try Compressor.compressImage(png, reduction: 0.5)
        XCTAssertLessThanOrEqual(Double(jpeg.count), Double(png.count) * 0.5)
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertNoThrow(try CaptureResult(data: jpeg, type: .jpeg, filename: "x.jpg"))
    }

    func testVideoCompressionWritesSmallerPlayableFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("in.mp4"), output = folder.appendingPathComponent("out.mp4")
        try await writeNoiseVideo(to: source)

        try await Compressor.exportVideo(from: source, to: output, options: Compressor.VideoOptions(reduction: 0.6))

        let before = try XCTUnwrap(source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let after = try XCTUnwrap(output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(after, before)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        XCTAssertEqual(duration, 1, accuracy: 0.2)
    }

    func testGIFHasOneFramePerTickAndLoops() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("in.mp4"), output = folder.appendingPathComponent("out.gif")
        try await writeNoiseVideo(to: source)
        try await GIFEncoder.convert(source, to: output, frameRate: 10, maxDimension: 160)
        let gif = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(gif), 10)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(gif, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 160)
        let file = CGImageSourceCopyProperties(gif, nil) as? [CFString: Any]
        let loop = (file?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
        XCTAssertEqual(loop, 0)
    }

    /// Pausing a recording leaves one file per stretch, which are joined when it stops.
    @MainActor
    func testRecordingSegmentsJoinIntoOneVideo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("1.mp4"), second = folder.appendingPathComponent("2.mp4")
        try await writeNoiseVideo(to: first)
        try await writeNoiseVideo(to: second)
        let output = try await Recording.join([first, second], into: folder.appendingPathComponent("out.mp4"))
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.2)
    }

    func testVideoExportCanEncodeHEVC() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("in.mp4"), output = folder.appendingPathComponent("out.mp4")
        try await writeNoiseVideo(to: source)

        var options = Compressor.VideoOptions()
        options.hevc = true
        try await Compressor.exportVideo(from: source, to: output, options: options)

        let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .video)
        let formats = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_HEVC)
    }

    func testVideoExportTrimsAndHalvesResolution() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("in.mp4"), output = folder.appendingPathComponent("out.mp4")
        try await writeNoiseVideo(to: source)

        var options = Compressor.VideoOptions()
        options.halfResolution = true
        options.timeRange = CMTimeRange(start: CMTime(value: 1, timescale: 4), end: CMTime(value: 3, timescale: 4))
        try await Compressor.exportVideo(from: source, to: output, options: options)

        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 0.5, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size.width, 160)
        XCTAssertEqual(size.height, 120)
    }

    @MainActor
    func testAnnotationExportUsesJPEGWhenCompressing() throws {
        let source = try XCTUnwrap(NSImage(data: noisyPNG())?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let document = AnnotationDocument(image: source, reduction: 0.5)
        XCTAssertEqual(try XCTUnwrap(document.export()).type, .png)
        document.compresses = true
        let export = try XCTUnwrap(document.export())
        XCTAssertEqual(export.type, .jpeg)
        XCTAssertTrue(export.filename.hasSuffix(".jpg"))
    }

    /// When the save folder is gone, for example an unplugged drive, the parts are joined into the
    /// recovery folder instead of being thrown away with the temporary folder.
    @MainActor
    func testFootageIsKeptWhenTheSaveFolderIsGone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("1.mp4"), second = folder.appendingPathComponent("2.mp4")
        try await writeNoiseVideo(to: first)
        try await writeNoiseVideo(to: second)
        let unplugged = URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/Recording.mp4")
        do {
            _ = try await Recording.join([first, second], into: unplugged)
            XCTFail("Joining onto a missing volume should fail")
        } catch {}

        let recovery = folder.appendingPathComponent("Recovered", isDirectory: true)
        let keptFile = await RecordingRecovery.keep([first, second], named: "Recording", in: recovery)
        let kept = try XCTUnwrap(keptFile)
        XCTAssertEqual(kept.lastPathComponent, "Recording.mp4")
        let duration = try await AVURLAsset(url: kept).load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.2)

        // A second failure with the same name doesn't overwrite the first.
        let again = folder.appendingPathComponent("3.mp4")
        try await writeNoiseVideo(to: again)
        let keptAgain = await RecordingRecovery.keep([again], named: "Recording", in: recovery)
        let againKept = try XCTUnwrap(keptAgain)
        XCTAssertEqual(againKept.lastPathComponent, "Recording 2.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }

    /// Parts that can't be joined are still kept as they are.
    func testUnjoinablePartsAreKeptAsTheyAre() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("1.mp4"), second = folder.appendingPathComponent("2.mp4")
        try Data("not a video".utf8).write(to: first)
        try Data("still not a video".utf8).write(to: second)
        let recovery = folder.appendingPathComponent("Recovered", isDirectory: true)
        let keptFile = await RecordingRecovery.keep([first, second], named: "Recording", in: recovery)
        let kept = try XCTUnwrap(keptFile)
        XCTAssertEqual(kept.lastPathComponent, "Recording")
        let contents = try FileManager.default.contentsOfDirectory(atPath: kept.path).sorted()
        XCTAssertEqual(contents, ["Part 1.mp4", "Part 2.mp4"])
    }

    func testNothingIsKeptWithoutFootage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let empty = folder.appendingPathComponent("1.mp4")
        FileManager.default.createFile(atPath: empty.path, contents: Data())
        let kept = await RecordingRecovery.keep([empty], named: "Recording", in: folder.appendingPathComponent("Recovered"))
        XCTAssertNil(kept)
    }

    private func writeNoiseVideo(to url: URL) async throws {
        let width = 320, height = 240
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            for i in 0..<(CVPixelBufferGetBytesPerRow(pixels) * height) { base[i] = .random(in: 0...255) }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
