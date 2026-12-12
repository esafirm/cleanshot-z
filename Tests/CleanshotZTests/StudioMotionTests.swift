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
