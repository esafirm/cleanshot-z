import XCTest
@testable import CleanshotZ

final class AfterCaptureTests: XCTestCase {
    func testDefaultsShowTheOverlay() {
        let settings = AfterCaptureSettings()
        XCTAssertEqual(settings.actions(screenshot: true), [.overlay])
        XCTAssertEqual(settings.actions(screenshot: false), [.overlay, .save])
    }

    func testColumnsOnlyApplyTheirActions() {
        var settings = AfterCaptureSettings()
        settings.set(.editVideo, recording: false, on: true)
        settings.set(.pin, recording: false, on: true)
        settings.set(.pin, recording: true, on: true)
        settings.set(.editVideo, recording: true, on: true)
        settings.set(.overlay, recording: true, on: false)
        XCTAssertEqual(settings.actions(screenshot: true), [.overlay, .pin])
        XCTAssertEqual(settings.actions(screenshot: false), [.save, .editVideo])
        // GIFs use the recording column without the video editor.
        XCTAssertEqual(settings.actions(screenshot: true, gif: true), [.save])
    }

    func testRoundTripsThroughJSON() throws {
        var settings = AfterCaptureSettings()
        settings.set(.copy, recording: false, on: true)
        let decoded = try JSONDecoder().decode(AfterCaptureSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        XCTAssertTrue(decoded.contains(.copy, recording: false))
        XCTAssertFalse(decoded.contains(.copy, recording: true))
    }
}
