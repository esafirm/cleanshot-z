import AVFoundation
@testable import CleanshotZ
import CoreImage
import ImageIO
import os
import XCTest

final class StudioTimelineTests: XCTestCase {
    func testEmptyClipsKeepTheWholeRecording() {
        let timeline = StudioTimeline(clips: [], sourceDuration: 10)
        XCTAssertEqual(timeline.clips, [StudioClip(start: 0, end: 10)])
        XCTAssertEqual(timeline.duration, 10)
        XCTAssertEqual(timeline.sourceTime(output: 4), 4)
    }

    func testMapsTimeAcrossClips() throws {
        // Keeps 2–5 and 7–9 of a 10 second recording.
        let timeline = StudioTimeline(clips: [.init(start: 2, end: 5), .init(start: 7, end: 9)], sourceDuration: 10)
        XCTAssertEqual(timeline.duration, 5, accuracy: 1e-9)
        XCTAssertEqual(timeline.sourceTime(output: 0), 2, accuracy: 1e-9)
        XCTAssertEqual(timeline.sourceTime(output: 3.5), 7.5, accuracy: 1e-9)
        XCTAssertEqual(timeline.sourceTime(output: 99), 9, accuracy: 1e-9, "Past the end shows the last frame")
        XCTAssertEqual(try XCTUnwrap(timeline.outputTime(source: 8)), 4, accuracy: 1e-9)
        XCTAssertNil(timeline.outputTime(source: 6), "Cut")
        XCTAssertEqual(timeline.nearestKept(source: 5.4), 5)
        XCTAssertEqual(timeline.nearestKept(source: 6.8), 7)
    }

    func testClipsAreClampedToTheRecording() {
        let timeline = StudioTimeline(clips: [.init(start: -1, end: 3), .init(start: 9.95, end: 12)], sourceDuration: 10)
        XCTAssertEqual(timeline.clips, [StudioClip(start: 0, end: 3)], "A sliver past the end is dropped")
    }
}

final class StudioLayoutTests: XCTestCase {
    private let video = CGSize(width: 2000, height: 1000)

    func testNoBackgroundShowsTheScreenEdgeToEdge() {
        var background = StudioBackground()
        background.visible = false
        let layout = StudioLayout(video: video, background: background, box: (3840, 2160))
        XCTAssertEqual(layout.renderSize, video)
        XCTAssertEqual(layout.screen, CGRect(origin: .zero, size: video))
        XCTAssertEqual(layout.cornerRadius, 0)
    }

    func testPaddingSurroundsTheScreen() {
        var background = StudioBackground()
        background.padding = 0.1
        let layout = StudioLayout(video: video, background: background, box: (3840, 2160))
        XCTAssertEqual(layout.renderSize, CGSize(width: 2400, height: 1400))
        XCTAssertEqual(layout.screen, CGRect(x: 200, y: 200, width: 2000, height: 1000))
    }

    func testAspectWidensTheCanvas() {
        var background = StudioBackground()
        background.padding = 0.1
        background.aspect = .square
        let canvas = StudioLayout.canvas(video: video, background: background)
        XCTAssertEqual(canvas, CGSize(width: 2400, height: 2400))
        let layout = StudioLayout(video: video, background: background, box: (3840, 2160))
        XCTAssertEqual(layout.renderSize, CGSize(width: 2160, height: 2160), "Fits the short side of the box")
        XCTAssertEqual(layout.screen.width / layout.screen.height, 2, accuracy: 1e-6)
        XCTAssertEqual(layout.screen.midX, 1080, accuracy: 1e-6)
    }

    func testVerticalCanvasTurnsTheBox() {
        var background = StudioBackground()
        background.aspect = .vertical
        let layout = StudioLayout(video: video, background: background, box: (1920, 1080))
        XCTAssertEqual(layout.renderSize, CGSize(width: 1080, height: 1920))
    }

    func testRenderSizesAreEven() {
        let size = StudioLayout.fit(CGSize(width: 1001, height: 333), in: (3840, 2160))
        XCTAssertEqual(Int(size.width) % 2, 0)
        XCTAssertEqual(Int(size.height) % 2, 0)
    }
}

final class StudioEventLookupTests: XCTestCase {
    func testCursorPositionIsInterpolated() throws {
        var log = StudioEventLog(width: 100, height: 100, scale: 1)
        log.cursor = [.init(t: 0, x: 0, y: 0), .init(t: 1, x: 10, y: 20), .init(t: 2, x: 10, y: 20)]
        let middle = try XCTUnwrap(log.cursorPosition(at: 0.5))
        XCTAssertEqual(middle.x, 5, accuracy: 1e-9)
        XCTAssertEqual(middle.y, 10, accuracy: 1e-9)
        XCTAssertEqual(log.cursorPosition(at: -1), CGPoint.zero)
        XCTAssertEqual(log.cursorPosition(at: 5), CGPoint(x: 10, y: 20))
        XCTAssertNil(StudioEventLog(width: 1, height: 1, scale: 1).cursorPosition(at: 0))
    }

    func testShapeAndClicksAtATime() {
        var log = StudioEventLog(width: 100, height: 100, scale: 1)
        log.cursorShapes = [.init(t: 0, id: "arrow"), .init(t: 2, id: "beam")]
        log.clicks = [.init(t: 1, x: 0, y: 0, button: .left, down: true), .init(t: 1.1, x: 0, y: 0, button: .left, down: false)]
        XCTAssertEqual(log.cursorShape(at: 1.9), "arrow")
        XCTAssertEqual(log.cursorShape(at: 2), "beam")
        XCTAssertEqual(log.activeClicks(at: 1.2).count, 1, "Only the press animates")
        XCTAssertEqual(log.activeClicks(at: 1.2).first?.progress ?? 0, 0.2 / StudioEventLog.clickDuration, accuracy: 1e-9)
        XCTAssertTrue(log.activeClicks(at: 0.9).isEmpty)
        XCTAssertTrue(log.activeClicks(at: 1 + StudioEventLog.clickDuration).isEmpty)
    }
}

final class StudioProjectFileTests: XCTestCase {
    func testOlderProjectGetsDefaults() throws {
        let json = #"{"version":1,"name":"Demo","created":"2026-12-11T10:00:00Z"}"#
        let project = try StudioLibrary.decodeProject(Data(json.utf8))
        XCTAssertEqual(project.name, "Demo")
        XCTAssertEqual(project.version, StudioProject.currentVersion)
        XCTAssertEqual(project.clips, [])
        XCTAssertEqual(project.cursor, StudioCursorStyle())
        XCTAssertEqual(project.background, StudioBackground())
    }

    func testMissingNestedSettingsGetDefaults() throws {
        let json = #"{"version":2,"name":"Demo","created":"2026-12-11T10:00:00Z","cursor":{"size":3},"background":{"fill":"solid 2"}}"#
        let project = try StudioLibrary.decodeProject(Data(json.utf8))
        XCTAssertEqual(project.cursor.size, 3)
        XCTAssertTrue(project.cursor.visible)
        XCTAssertEqual(project.background.fill, .solid(2))
        XCTAssertEqual(project.background.padding, StudioBackground().padding)
    }

    func testProjectRoundTrips() throws {
        var project = StudioProject(name: "Demo", created: Date(timeIntervalSince1970: 1_800_000_000))
        project.clips = [.init(start: 1, end: 4)]
        project.background.fill = .wallpaper
        project.cursor.clickColor = StudioColor(red: 1, green: 0.5, blue: 0)
        project.export.codec = .hevc
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try StudioLibrary.save(project, to: url)
        XCTAssertEqual(try StudioLibrary.decodeProject(Data(contentsOf: url)), project)
    }
}

final class StudioRenderStateTests: XCTestCase {
    /// A 200×100 red recording of a 100×50 point area, on a blue backdrop with 20 pixels of padding.
    private func render(cursorAt point: CGPoint?, cursorVisible: Bool = true) throws -> (CGImage, StudioLayout) {
        var project = StudioProject(name: "Test", created: .now)
        project.background = StudioBackground(visible: true, fill: .solid(3), padding: 0.1, cornerRadius: 0, shadow: false, aspect: .auto)
        project.cursor.size = 1
        project.cursor.visible = cursorVisible
        var events = StudioEventLog(width: 100, height: 50, scale: 2)
        if let point { events.cursor = [.init(t: 0, x: point.x, y: point.y)] }
        events.cursorShapes = [.init(t: 0, id: "dot")]
        // A 10×10 pixel green square drawn as a 5×5 point cursor with its hotspot at the top left.
        let sprite = StudioCursorSprite(image: CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10)),
                                        size: CGSize(width: 5, height: 5), hotspot: .zero)
        let state = StudioRenderState(project: project, video: CGSize(width: 200, height: 100), duration: 1, events: events,
                                      cursors: ["dot": sprite], arrow: nil, wallpaper: nil, box: (3840, 2160))
        let frame = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = state.render(screen: frame, outputTime: 0)
        let cgImage = try XCTUnwrap(CIContext().createCGImage(image, from: CGRect(origin: .zero, size: state.layout.renderSize),
                                                              format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
        return (cgImage, state.layout)
    }

    /// The pixel at `x`, `y` measured from the bottom left, as 0–255 RGB.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    func testDrawsBackdropScreenAndCursor() throws {
        let (image, layout) = try render(cursorAt: CGPoint(x: 25, y: 10))
        XCTAssertEqual(layout.renderSize, CGSize(width: 240, height: 140))
        let corner = pixel(image, 5, 5)
        XCTAssertTrue(corner.2 > 200 && corner.0 < 40, "Backdrop is blue, got \(corner)")
        let screen = pixel(image, 150, 40)
        XCTAssertTrue(screen.0 > 200 && screen.1 < 40 && screen.2 < 40, "Screen is red, got \(screen)")
        // The tip at (25, 10) points is pixel (50, 20) of the recording: x 70, y 120 − 20 = 100 on the canvas.
        // The 5 point cursor is 10 pixels, hanging down and right from the tip.
        let cursor = pixel(image, 75, 95)
        XCTAssertTrue(cursor.1 > 200 && cursor.0 < 40, "Cursor is green, got \(cursor)")
        let aboveTip = pixel(image, 75, 103)
        XCTAssertTrue(aboveTip.0 > 200 && aboveTip.1 < 40, "Above the tip is the screen, got \(aboveTip)")
    }

    func testHiddenCursorIsNotDrawn() throws {
        let (image, _) = try render(cursorAt: CGPoint(x: 25, y: 10), cursorVisible: false)
        let spot = pixel(image, 75, 95)
        XCTAssertTrue(spot.0 > 200 && spot.1 < 40, "Screen shows through, got \(spot)")
    }

    func testCursorOutsideTheScreenIsClipped() throws {
        // Far to the left of the recording, over the padding.
        let (image, _) = try render(cursorAt: CGPoint(x: -8, y: 10))
        let spot = pixel(image, 7, 95)
        XCTAssertTrue(spot.2 > 200 && spot.1 < 160, "Backdrop shows, got \(spot)")
    }
}

final class StudioExporterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("StudioExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// One second of 30 fps gray video.
    private func makeProject() async throws -> URL {
        let project = try StudioLibrary.newProject(in: folder)
        let size = CGSize(width: 320, height: 180)
        let writer = try AVAssetWriter(outputURL: StudioLibrary.screen(project), fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), 128, CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        var events = StudioEventLog(width: 160, height: 90, scale: 2)
        events.cursor = [.init(t: 0, x: 10, y: 10), .init(t: 1, x: 150, y: 80)]
        try StudioLibrary.save(events, to: StudioLibrary.events(project))
        return project
    }

    @MainActor
    func testExportsTheEditedVideo() async throws {
        let project = try await makeProject()
        let assets = try await StudioAssets.load(project)
        var document = StudioProject(name: "Test", created: .now)
        document.clips = [.init(start: 0.25, end: 0.75)]
        document.export.fps = 30
        let output = folder.appendingPathComponent("out.mp4")
        try await StudioExporter.export(document, assets: assets, to: output)

        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 0.5, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let (size, formats) = try await track.load(.naturalSize, .formatDescriptions)
        XCTAssertEqual(size, StudioExporter.renderSize(document, video: CGSize(width: 320, height: 180)))
        XCTAssertGreaterThan(size.width, 320, "The background adds padding")
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)
    }

    @MainActor
    func testExportsAroundACutInTheMiddle() async throws {
        let project = try await makeProject()
        let assets = try await StudioAssets.load(project)
        var document = StudioProject(name: "Test", created: .now)
        // Keeps 0–0.3 and 0.6–1: 0.7 seconds.
        document.clips = [.init(start: 0, end: 0.3), .init(start: 0.6, end: 1)]
        document.export.fps = 30
        let output = folder.appendingPathComponent("cut.mp4")
        try await StudioExporter.export(document, assets: assets, to: output)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        XCTAssertEqual(duration, 0.7, accuracy: 0.1)
    }

    @MainActor
    func testCancelledExportLeavesNoFile() async throws {
        let project = try await makeProject()
        let assets = try await StudioAssets.load(project)
        let output = folder.appendingPathComponent("cancelled.mp4")
        let task = Task { try await StudioExporter.export(StudioProject(name: "Test", created: .now), assets: assets, to: output) }
        task.cancel()
        do {
            try await task.value
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    @MainActor
    func testExportsALoopingGIF() async throws {
        let project = try await makeProject()
        let assets = try await StudioAssets.load(project)
        var document = StudioProject(name: "Test", created: .now)
        document.export.format = .gif
        let output = folder.appendingPathComponent("out.gif")
        let reports = OSAllocatedUnfairLock(initialState: [Double]())
        try await StudioExporter.export(document, assets: assets, to: output) { value in
            reports.withLock { $0.append(value) }
        }

        let gif = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(gif), Int(GIFEncoder.defaultFrameRate), "One second at the GIF frame rate")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(gif, 0, nil) as? [CFString: Any])
        let size = StudioExporter.renderSize(document, video: CGSize(width: 320, height: 180))
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, Int(size.width))
        XCTAssertLessThanOrEqual(size.width, GIFEncoder.defaultMaxDimension)
        XCTAssertEqual(reports.withLock { $0.last }, 1)
        let leftovers = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Studio GIF ") }
        XCTAssertTrue(leftovers.isEmpty, "The video the GIF was made from is removed")
    }

    @MainActor
    func testExportsHEVC() async throws {
        let project = try await makeProject()
        let assets = try await StudioAssets.load(project)
        var document = StudioProject(name: "Test", created: .now)
        document.export.codec = .hevc
        document.export.fps = 30
        let output = folder.appendingPathComponent("hevc.mp4")
        try await StudioExporter.export(document, assets: assets, to: output)
        let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .video)
        let formats = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_HEVC)
    }
}
