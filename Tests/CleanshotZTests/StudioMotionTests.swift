import XCTest
@testable import CleanshotZ

final class StudioCursorPathTests: XCTestCase {
    /// Rests at x 100 for a second, then jumps to x 500 and rests there for two seconds.
    private func jumpLog(clickAt click: Double? = nil) -> StudioEventLog {
        var log = StudioEventLog(width: 1000, height: 600, scale: 2)
        log.cursor = [.init(t: 0, x: 100, y: 300), .init(t: 1, x: 100, y: 300), .init(t: 1.01, x: 500, y: 300), .init(t: 3, x: 500, y: 300)]
        if let click {
            log.clicks = [.init(t: click, x: 500, y: 300, button: .left, down: true)]
        }
        return log
    }

    func testWithoutSmoothingFollowsTheLog() {
        var style = StudioCursorStyle()
        style.smoothing = 0
        let path = StudioCursorPath(events: jumpLog(), style: style)
        XCTAssertEqual(path.position(at: 0.5)?.x ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(path.position(at: 1.5)?.x ?? 0, 500, accuracy: 0.01)
    }

    func testSmoothingGlidesWithoutOvershoot() throws {
        let path = StudioCursorPath(events: jumpLog(), style: StudioCursorStyle())
        let soon = try XCTUnwrap(path.position(at: 1.05)).x
        XCTAssertGreaterThan(soon, 100)
        XCTAssertLessThan(soon, 450, "The cursor should still be on its way shortly after the jump")
        XCTAssertEqual(path.position(at: 2.9)?.x ?? 0, 500, accuracy: 2, "It settles on the real position")
        for step in 0..<300 {
            let x = try XCTUnwrap(path.position(at: 1 + Double(step) / 150)).x
            XCTAssertLessThanOrEqual(x, 500.01, "A critically damped spring never passes its target")
        }
    }

    func testMoreSmoothingIsSlower() throws {
        var light = StudioCursorStyle(), heavy = StudioCursorStyle()
        light.smoothing = 0.2
        heavy.smoothing = 1
        let lightX = try XCTUnwrap(StudioCursorPath(events: jumpLog(), style: light).position(at: 1.1)).x
        let heavyX = try XCTUnwrap(StudioCursorPath(events: jumpLog(), style: heavy).position(at: 1.1)).x
        XCTAssertGreaterThan(lightX, heavyX)
    }

    func testClickPinsTheCursorToTheRealPosition() throws {
        let log = jumpLog(clickAt: 1.05)
        let pinned = try XCTUnwrap(StudioCursorPath(events: log, style: StudioCursorStyle()).position(at: 1.05))
        XCTAssertEqual(pinned.x, 500, accuracy: 1, "The click lands where it really happened")
        let free = try XCTUnwrap(StudioCursorPath(events: jumpLog(), style: StudioCursorStyle()).position(at: 1.05))
        XCTAssertLessThan(free.x, 450)
    }

    func testHideWhenIdleFadesOutAndBackIn() {
        var log = StudioEventLog(width: 1000, height: 600, scale: 2)
        log.cursor = [.init(t: 0, x: 100, y: 100), .init(t: 4, x: 100, y: 100), .init(t: 4.2, x: 300, y: 100), .init(t: 5, x: 300, y: 100)]
        var style = StudioCursorStyle()
        style.hidesWhenIdle = true
        let path = StudioCursorPath(events: log, style: style)
        XCTAssertEqual(path.opacity(at: 1), 1)
        XCTAssertEqual(path.opacity(at: 3), 0, accuracy: 0.001, "Faded out after resting for two seconds")
        XCTAssertEqual(path.opacity(at: 4.3), 1, accuracy: 0.001, "Back once it moves")
        style.hidesWhenIdle = false
        XCTAssertEqual(StudioCursorPath(events: log, style: style).opacity(at: 3), 1)
    }

    func testOldProjectsGetTheNewCursorSettings() throws {
        let old = #"{"version":2,"name":"Old","created":"2026-12-01T10:00:00Z","cursor":{"visible":true,"size":2}}"#
        let project = try StudioLibrary.decodeProject(Data(old.utf8))
        XCTAssertEqual(project.cursor.size, 2)
        XCTAssertEqual(project.cursor.smoothing, StudioCursorStyle().smoothing)
        XCTAssertFalse(project.cursor.hidesWhenIdle)
    }
}

final class StudioSmartZoomTests: XCTestCase {
    private func log(clicks: [(Double, Double)], typing: [Double] = []) -> StudioEventLog {
        var log = StudioEventLog(width: 1000, height: 600, scale: 2)
        log.clicks = clicks.map { .init(t: $0.0, x: $0.1, y: 100, button: .left, down: true) }
            + clicks.map { .init(t: $0.0 + 0.1, x: $0.1, y: 100, button: .left, down: false) }
        log.typing = typing
        return log
    }

    func testNearbyClicksZoomTogether() {
        let zooms = StudioZoom.auto(from: log(clicks: [(3, 100), (4, 150), (5.5, 200)]), duration: 20)
        XCTAssertEqual(zooms.count, 1)
        XCTAssertEqual(zooms[0].start, 2.5, accuracy: 1e-9)
        XCTAssertEqual(zooms[0].end, 7, accuracy: 1e-9)
        XCTAssertTrue(zooms[0].auto)
        XCTAssertEqual(zooms[0].scale, StudioZoom.defaultScale)
    }

    func testFarApartClicksZoomSeparately() {
        let zooms = StudioZoom.auto(from: log(clicks: [(2, 100), (10, 100), (16, 900)]), duration: 20)
        XCTAssertEqual(zooms.count, 3)
    }

    func testOverlappingZoomsMerge() {
        // Far apart on screen makes two clusters, but their spans overlap, so it's one zoom that pans across.
        let zooms = StudioZoom.auto(from: log(clicks: [(2, 100), (3, 900)]), duration: 20)
        XCTAssertEqual(zooms.count, 1)
        XCTAssertEqual(zooms[0].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(zooms[0].end, 4.5, accuracy: 1e-9)
    }

    func testTypingBurstZooms() {
        let few = StudioZoom.auto(from: log(clicks: [], typing: [1, 1.2, 1.4]), duration: 20)
        XCTAssertTrue(few.isEmpty, "A few key presses aren't typing")
        let burst = StudioZoom.auto(from: log(clicks: [], typing: stride(from: 5.0, through: 7, by: 0.25).map { $0 }), duration: 20)
        XCTAssertEqual(burst.count, 1)
        XCTAssertEqual(burst[0].start, 4.5, accuracy: 1e-9)
        XCTAssertEqual(burst[0].end, 8, accuracy: 1e-9)
    }

    func testZoomsStayInsideTheRecording() {
        let zooms = StudioZoom.auto(from: log(clicks: [(0.1, 100), (9.9, 800)]), duration: 10)
        XCTAssertEqual(zooms.count, 2)
        XCTAssertEqual(zooms[0].start, 0)
        XCTAssertEqual(zooms[1].end, 10)
        XCTAssertGreaterThanOrEqual(zooms[1].duration, StudioZoom.minimumLength)
    }

    func testAutoZoomsAreAddedOnce() {
        var project = StudioProject(name: "Test", created: .now)
        let events = log(clicks: [(3, 100)])
        project.addAutoZooms(events: events, duration: 10)
        XCTAssertEqual(project.zooms.count, 1)
        XCTAssertTrue(project.autoZoomed)
        project.zooms = []
        project.addAutoZooms(events: events, duration: 10)
        XCTAssertTrue(project.zooms.isEmpty, "Deleted zooms don't come back")
    }

    func testOldProjectsGetZoomsOnce() throws {
        let old = #"{"version":2,"name":"Old","created":"2026-12-01T10:00:00Z"}"#
        let project = try StudioLibrary.decodeProject(Data(old.utf8))
        XCTAssertFalse(project.autoZoomed)
        XCTAssertTrue(project.zooms.isEmpty)
    }
}

final class StudioCameraTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 500)

    private func camera(_ zooms: [StudioZoom], duration: Double = 10, clips: [StudioClip] = [],
                        target: @escaping (StudioZoom, Double) -> CGPoint? = { _, _ in CGPoint(x: 900, y: 250) }) -> StudioCamera {
        StudioCamera(zooms: zooms, timeline: StudioTimeline(clips: clips, sourceDuration: duration), canvas: canvas, target: target)
    }

    func testNoZoomShowsTheWholeCanvas() {
        let view = camera([]).view(at: 3)
        XCTAssertEqual(view.level, 1)
        XCTAssertEqual(view.center, CGPoint(x: 500, y: 250))
        XCTAssertEqual(camera([]).transform(at: 3), .identity)
    }

    func testZoomEasesInAndOut() {
        let cam = camera([StudioZoom(start: 2, end: 6, scale: 2)])
        XCTAssertEqual(cam.view(at: 1).level, 1)
        XCTAssertEqual(cam.view(at: 2.3).level, 1.5, accuracy: 0.02, "Halfway through the ease in")
        XCTAssertEqual(cam.view(at: 4).level, 2, accuracy: 1e-6)
        XCTAssertEqual(cam.view(at: 7).level, 1)
    }

    func testViewStaysInsideTheCanvas() {
        // The cursor sits near the right edge: the view stops at the edge rather than showing past it.
        let view = camera([StudioZoom(start: 0, end: 10, scale: 2)]).view(at: 5)
        XCTAssertEqual(view.center.x, 750, accuracy: 1e-6)
        XCTAssertEqual(view.center.y, 250, accuracy: 1e-6)
    }

    func testFollowsTheCursorSmoothly() {
        // The cursor jumps from the left to the middle at 5 seconds.
        let cam = camera([StudioZoom(start: 0, end: 10, scale: 4)]) { _, source in
            CGPoint(x: source < 5 ? 300 : 500, y: 250)
        }
        XCTAssertEqual(cam.view(at: 4.9).center.x, 300, accuracy: 1)
        let moving = cam.view(at: 5.1).center.x
        XCTAssertGreaterThan(moving, 300)
        XCTAssertLessThan(moving, 480, "The pan eases rather than jumping")
        XCTAssertEqual(cam.view(at: 7).center.x, 500, accuracy: 2)
    }

    func testSmallMovesInsideTheDeadZoneDontPan() {
        let cam = camera([StudioZoom(start: 0, end: 10, scale: 2)]) { _, source in
            CGPoint(x: source < 5 ? 400 : 450, y: 250)
        }
        // At 2× the view is 500 wide, so a 50 point move stays inside the middle half.
        XCTAssertEqual(cam.view(at: 8).center.x, 400, accuracy: 1)
    }

    func testZoomsFollowCutsInSourceTime() {
        // The zoom covers 6–8 of the recording. With 0–5 cut away it plays at 1–3 of the edited video.
        let cam = camera([StudioZoom(start: 6, end: 8, scale: 2)], clips: [.init(start: 5, end: 10)])
        XCTAssertEqual(cam.view(at: 2).level, 2, accuracy: 0.01)
        XCTAssertEqual(cam.view(at: 4).level, 1)
    }
}

final class StudioZoomRenderTests: XCTestCase {
    /// A 200×100 red recording with 20 pixels of blue padding, a 10 pixel green cursor at point (25, 10), and a
    /// 2× zoom over the whole 3 seconds.
    private func render(at time: Double, zoomed: Bool) throws -> CGImage {
        var project = StudioProject(name: "Test", created: .now)
        project.background = StudioBackground(visible: true, fill: .solid(3), padding: 0.1, cornerRadius: 0, shadow: false, aspect: .auto)
        project.cursor.size = 1
        if zoomed { project.zooms = [StudioZoom(start: 0, end: 3, scale: 2)] }
        var events = StudioEventLog(width: 100, height: 50, scale: 2)
        events.cursor = [.init(t: 0, x: 25, y: 10)]
        events.cursorShapes = [.init(t: 0, id: "dot")]
        let sprite = StudioCursorSprite(image: CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10)),
                                        size: CGSize(width: 5, height: 5), hotspot: .zero)
        let state = StudioRenderState(project: project, video: CGSize(width: 200, height: 100), duration: 3, events: events,
                                      cursors: ["dot": sprite], arrow: nil, wallpaper: nil, box: (3840, 2160))
        let frame = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = state.render(screen: frame, outputTime: time)
        return try XCTUnwrap(CIContext().createCGImage(image, from: CGRect(origin: .zero, size: state.layout.renderSize),
                                                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    func testZoomFillsTheFrameAroundTheCursor() throws {
        let plain = try render(at: 1, zoomed: false)
        let zoomed = try render(at: 1, zoomed: true)
        XCTAssertEqual(zoomed.width, 240, "Zooming keeps the frame size")
        // Pixel (60, 5) is padding without the zoom. Zoomed 2× around the cursor at canvas (70, 100), it shows
        // canvas (40, 67.5), inside the screen.
        let before = pixel(plain, 60, 5), after = pixel(zoomed, 60, 5)
        XCTAssertTrue(before.2 > 200 && before.0 < 40, "Padding is blue, got \(before)")
        XCTAssertTrue(after.0 > 200 && after.2 < 40, "Zoomed in on the screen, got \(after)")
        // The cursor tip lands in the middle of the frame, now 20 pixels big.
        let cursor = pixel(zoomed, 135, 55)
        XCTAssertTrue(cursor.1 > 200 && cursor.0 < 40, "The cursor grows with the zoom, got \(cursor)")
    }
}

final class StudioClipEditTests: XCTestCase {
    private let whole = StudioTimeline(clips: [], sourceDuration: 10)

    func testSplitMakesTwoClipsThatPlayTheSame() throws {
        let clips = try XCTUnwrap(whole.splitting(at: 4, minimum: 0.3))
        XCTAssertEqual(clips, [.init(start: 0, end: 4), .init(start: 4, end: 10)])
        XCTAssertEqual(StudioTimeline(clips: clips, sourceDuration: 10).duration, 10)
    }

    func testSplitTooCloseToAnEdgeIsRefused() {
        XCTAssertNil(whole.splitting(at: 0.1, minimum: 0.3))
        XCTAssertNil(whole.splitting(at: 9.8, minimum: 0.3))
    }

    func testSplitInACutPartIsRefused() {
        let timeline = StudioTimeline(clips: [.init(start: 0, end: 3), .init(start: 6, end: 10)], sourceDuration: 10)
        XCTAssertNil(timeline.splitting(at: 4.5, minimum: 0.3))
    }

    func testDeletingTheMiddleCutsItOut() throws {
        let split = StudioTimeline(clips: try XCTUnwrap(whole.splitting(at: 3, minimum: 0.3)), sourceDuration: 10)
        let three = StudioTimeline(clips: try XCTUnwrap(split.splitting(at: 6, minimum: 0.3)), sourceDuration: 10)
        let cut = StudioTimeline(clips: try XCTUnwrap(three.deleting(1)), sourceDuration: 10)
        XCTAssertEqual(cut.clips, [.init(start: 0, end: 3), .init(start: 6, end: 10)])
        XCTAssertEqual(cut.duration, 7)
        XCTAssertEqual(cut.sourceTime(output: 3.5), 6.5, accuracy: 1e-9)
    }

    func testTheLastClipCantBeDeleted() {
        XCTAssertNil(whole.deleting(0))
    }

    func testClipEdgesStopAtTheirNeighbors() throws {
        let timeline = StudioTimeline(clips: [.init(start: 0, end: 3), .init(start: 6, end: 10)], sourceDuration: 10)
        XCTAssertEqual(try XCTUnwrap(timeline.settingStart(1, to: 1, minimum: 0.3))[1].start, 3, "Stops at the end of the clip before")
        XCTAssertEqual(try XCTUnwrap(timeline.settingStart(1, to: 9.9, minimum: 0.3))[1].start, 9.7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(timeline.settingEnd(0, to: 8, minimum: 0.3, sourceDuration: 10))[0].end, 6, "Stops at the next clip")
        XCTAssertEqual(try XCTUnwrap(timeline.settingEnd(1, to: 12, minimum: 0.3, sourceDuration: 10))[1].end, 10)
        XCTAssertEqual(try XCTUnwrap(timeline.settingStart(0, to: -2, minimum: 0.3))[0].start, 0)
    }
}

final class StudioMotionBlurTests: XCTestCase {
    /// A 200×100 red recording with a 10 pixel green cursor that rests at point (10, 25), then dashes to (90, 25)
    /// between 1 and 1.2 seconds.
    private func state(blur: Double, zooms: [StudioZoom] = [], dash: Bool = true) -> StudioRenderState {
        var project = StudioProject(name: "Test", created: .now)
        project.background = StudioBackground(visible: true, fill: .solid(3), padding: 0.1, cornerRadius: 0, shadow: false, aspect: .auto)
        project.cursor.size = 1
        project.cursor.smoothing = 0
        project.motionBlur = blur
        project.zooms = zooms
        var events = StudioEventLog(width: 100, height: 50, scale: 2)
        events.cursor = dash ? [.init(t: 0, x: 10, y: 25), .init(t: 1, x: 10, y: 25), .init(t: 1.2, x: 90, y: 25)]
            : [.init(t: 0, x: 10, y: 25)]
        events.cursorShapes = [.init(t: 0, id: "dot")]
        let sprite = StudioCursorSprite(image: CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10)),
                                        size: CGSize(width: 5, height: 5), hotspot: .zero)
        return StudioRenderState(project: project, video: CGSize(width: 200, height: 100), duration: 3, events: events,
                                 cursors: ["dot": sprite], arrow: nil, wallpaper: nil, box: (3840, 2160))
    }

    /// Pixels in the frame with any green, and with nearly only green.
    private func green(_ state: StudioRenderState, at time: Double) throws -> (touched: Int, solid: Int) {
        let frame = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        let size = state.layout.renderSize
        let image = try XCTUnwrap(CIContext().createCGImage(state.render(screen: frame, outputTime: time),
                                                            from: CGRect(origin: .zero, size: size),
                                                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var touched = 0, solid = 0
        for index in stride(from: 0, to: data.count, by: 4) {
            if data[index + 1] > 40 { touched += 1 }
            if data[index + 1] > 230, data[index] < 30 { solid += 1 }
        }
        return (touched, solid)
    }

    func testStillFramesDrawOnce() {
        let still = state(blur: 1)
        XCTAssertEqual(still.blurSamples(outputTime: 0.5, source: 0.5), 1, "Nothing moves before the dash")
        XCTAssertEqual(still.blurSamples(outputTime: 2.5, source: 2.5), 1, "Nothing moves after the dash")
    }

    func testAFastCursorTakesMoreMoments() {
        let samples = state(blur: 1).blurSamples(outputTime: 1.1, source: 1.1)
        XCTAssertGreaterThan(samples, 2)
        XCTAssertLessThanOrEqual(samples, StudioRenderState.maxBlurSamples)
        XCTAssertEqual(state(blur: 0).blurSamples(outputTime: 1.1, source: 1.1), 1, "Off draws once")
        XCTAssertLessThanOrEqual(state(blur: 0.2).blurSamples(outputTime: 1.1, source: 1.1), samples,
                                 "Less blur keeps the shutter open for less time")
    }

    func testAZoomMoveBlursButAHeldZoomDoesNot() {
        let zoomed = state(blur: 1, zooms: [StudioZoom(start: 1, end: 3, scale: 2)], dash: false)
        // The zoom ramps in over its first 0.6 seconds.
        XCTAssertGreaterThan(zoomed.blurSamples(outputTime: 1.3, source: 1.3), 1, "Zooming in moves the screen")
        XCTAssertEqual(zoomed.blurSamples(outputTime: 2, source: 2), 1, "A held zoom on a still cursor is still")
    }

    func testTheDashingCursorSmears() throws {
        let sharp = try green(state(blur: 0), at: 1.1)
        let blurred = try green(state(blur: 1), at: 1.1)
        XCTAssertGreaterThan(sharp.solid, 0, "The sharp cursor is solid green")
        XCTAssertGreaterThan(blurred.touched, sharp.touched, "Blur spreads the cursor along its path")
        XCTAssertLessThan(blurred.solid, sharp.solid, "Blur thins the cursor out")
        let still = try green(state(blur: 1), at: 0.5)
        let stillSharp = try green(state(blur: 0), at: 0.5)
        XCTAssertEqual(still.touched, stillSharp.touched, "A resting cursor stays sharp")
    }
}
