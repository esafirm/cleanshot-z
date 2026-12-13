import AVFoundation
@testable import CleanshotZ
import CoreImage
import XCTest

final class StudioKeystrokeTests: XCTestCase {
    private var log: StudioEventLog {
        var log = StudioEventLog(width: 100, height: 50, scale: 2)
        log.keys = [.init(t: 1, label: "⌘C"), .init(t: 4, label: "⌘V"), .init(t: 4.5, label: "⌘S")]
        return log
    }

    func testShortcutShowsThenFades() throws {
        XCTAssertNil(log.keystroke(at: 0.9))
        XCTAssertEqual(try XCTUnwrap(log.keystroke(at: 1.04)).opacity, 0.5, accuracy: 0.01, "Fading in")
        let middle = try XCTUnwrap(log.keystroke(at: 1.8))
        XCTAssertEqual(middle.label, "⌘C")
        XCTAssertEqual(middle.opacity, 1)
        XCTAssertLessThan(try XCTUnwrap(log.keystroke(at: 2.5)).opacity, 1, "Fading out")
        XCTAssertNil(log.keystroke(at: 2.7))
    }

    func testNewerShortcutTakesOver() throws {
        XCTAssertEqual(try XCTUnwrap(log.keystroke(at: 4.6)).label, "⌘S")
    }

    func testLabelSpriteIsWiderForLongerShortcuts() throws {
        let short = try XCTUnwrap(StudioOverlays.keySprite("⌘C", style: StudioKeystrokeStyle(), short: 1080))
        let long = try XCTUnwrap(StudioOverlays.keySprite("⌃⌥⇧⌘F12", style: StudioKeystrokeStyle(), short: 1080))
        XCTAssertGreaterThan(long.extent.width, short.extent.width)
        var large = StudioKeystrokeStyle()
        large.size = .large
        let big = try XCTUnwrap(StudioOverlays.keySprite("⌘C", style: large, short: 1080))
        XCTAssertGreaterThan(big.extent.height, short.extent.height)
    }
}

final class StudioCameraOverlayTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 500)

    func testCornersAndSizes() {
        var style = StudioCameraStyle()
        style.size = .medium
        let rect = StudioOverlays.cameraRect(style, canvas: canvas, source: CGSize(width: 1280, height: 720))
        XCTAssertEqual(rect.height, 140)
        XCTAssertEqual(rect.width, 140, "Circles are square")
        XCTAssertEqual(rect.maxX, 980, "Bottom right, 4% in")
        XCTAssertEqual(rect.minY, 20)
        style.corner = .topLeft
        style.shape = .rectangle
        let top = StudioOverlays.cameraRect(style, canvas: canvas, source: CGSize(width: 1280, height: 720))
        XCTAssertEqual(top.minX, 20)
        XCTAssertEqual(top.maxY, 480)
        XCTAssertEqual(top.width / top.height, 16.0 / 9, accuracy: 0.01, "Rectangles keep the camera's shape")
    }

    func testCameraLinesUpWithClips() throws {
        // The camera started half a second after the screen, and is 5 seconds long.
        let source = try StudioCameraSource(asset: AVMutableComposition(), track: dummyTrack(), duration: 5, size: CGSize(width: 640, height: 480), offset: 0.5)
        let first = try XCTUnwrap(source.range(for: StudioClip(start: 0, end: 2)))
        XCTAssertEqual(first.0.start.seconds, 0, accuracy: 1e-6)
        XCTAssertEqual(first.0.end.seconds, 1.5, accuracy: 1e-6)
        XCTAssertEqual(first.startInClip, 0.5, accuracy: 1e-6, "No camera for the first half second")
        let later = try XCTUnwrap(source.range(for: StudioClip(start: 3, end: 8)))
        XCTAssertEqual(later.0.start.seconds, 2.5, accuracy: 1e-6)
        XCTAssertEqual(later.0.end.seconds, 5, accuracy: 1e-6, "The camera ends before the clip does")
        XCTAssertEqual(later.startInClip, 0, accuracy: 1e-6)
        XCTAssertNil(source.range(for: StudioClip(start: 6, end: 8)), "Past the end of the camera")
    }

    /// Any track will do where only the timing math is tested.
    private func dummyTrack() throws -> AVAssetTrack {
        let composition = AVMutableComposition()
        return try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
    }

    /// Renders a red screen with a camera frame that is white on its left half and black on its right half.
    private func render(_ edit: (inout StudioProject) -> Void) throws -> (CGImage, CGRect) {
        var project = StudioProject(name: "Test", created: .now)
        project.background.visible = false
        edit(&project)
        let events = StudioEventLog(width: 500, height: 250, scale: 2)
        let state = StudioRenderState(project: project, video: canvas, duration: 1, events: events, cursors: [:], arrow: nil,
                                      wallpaper: nil, box: (3840, 2160), cameraSize: CGSize(width: 400, height: 400))
        let screen = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: canvas))
        let camera = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 400))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 400)))
        let image = state.render(screen: screen, camera: camera, outputTime: 0.5)
        let cg = try XCTUnwrap(CIContext().createCGImage(image, from: CGRect(origin: .zero, size: canvas), format: .RGBA8,
                                                         colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
        return (cg, StudioOverlays.cameraRect(project.camera, canvas: canvas, source: CGSize(width: 400, height: 400)))
    }

    private func pixel(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (Int, Int, Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -Int(x), y: -Int(y), width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    func testCameraIsDrawnMirroredInItsCorner() throws {
        let (image, rect) = try render { $0.camera.shape = .roundedSquare }
        // Mirrored, the white half is on the right.
        let left = pixel(image, rect.minX + rect.width * 0.25, rect.midY)
        let right = pixel(image, rect.minX + rect.width * 0.75, rect.midY)
        XCTAssertTrue(left.0 < 40 && left.1 < 40, "Left is black, got \(left)")
        XCTAssertTrue(right.0 > 220 && right.1 > 220, "Right is white, got \(right)")
        let outside = pixel(image, rect.minX - 60, rect.midY)
        XCTAssertTrue(outside.0 > 200 && outside.1 < 60, "The screen shows around it, got \(outside)")
    }

    func testUnmirroredAndHiddenCamera() throws {
        let (image, rect) = try render { $0.camera.mirrored = false }
        let left = pixel(image, rect.minX + rect.width * 0.25, rect.midY)
        XCTAssertTrue(left.0 > 220 && left.1 > 220, "Left is white, got \(left)")
        let (hidden, _) = try render { $0.camera.visible = false }
        let spot = pixel(hidden, rect.midX, rect.midY)
        XCTAssertTrue(spot.0 > 200 && spot.1 < 60, "Only the screen, got \(spot)")
    }

    func testShortcutLabelIsDrawn() throws {
        var project = StudioProject(name: "Test", created: .now)
        project.background.visible = false
        var events = StudioEventLog(width: 500, height: 250, scale: 2)
        events.keys = [.init(t: 0.2, label: "⌘K")]
        let state = StudioRenderState(project: project, video: canvas, duration: 1, events: events, cursors: [:], arrow: nil,
                                      wallpaper: nil, box: (3840, 2160))
        let screen = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: canvas))
        func center(at time: Double) throws -> (Int, Int, Int) {
            let image = state.render(screen: screen, outputTime: time)
            let cg = try XCTUnwrap(CIContext().createCGImage(image, from: CGRect(origin: .zero, size: canvas), format: .RGBA8,
                                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
            // Bottom center, just inside the label's left padding.
            let sprite = try XCTUnwrap(StudioOverlays.keySprite("⌘K", style: project.keystrokes, short: 500))
            return pixel(cg, (canvas.width - sprite.extent.width) / 2 + 4, 30 + sprite.extent.height / 2)
        }
        let shown = try center(at: 1)
        XCTAssertTrue(shown.0 < 150, "A dark label, got \(shown)")
        let before = try center(at: 0.1)
        XCTAssertTrue(before.0 > 240, "Nothing before the key, got \(before)")
    }
}
