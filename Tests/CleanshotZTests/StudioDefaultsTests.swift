import XCTest
@testable import CleanshotZ

final class StudioDefaultsTests: XCTestCase {
    private var store: UserDefaults!
    private let suite = "StudioDefaultsTests"

    override func setUp() {
        store = UserDefaults(suiteName: suite)
        store.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        store.removePersistentDomain(forName: suite)
    }

    func testNothingSavedGivesTheStandardDefaults() {
        XCTAssertEqual(StudioDefaults.load(store), StudioDefaults())
    }

    func testSavedDefaultsRoundTrip() {
        var defaults = StudioDefaults()
        defaults.background.fill = .solid(2)
        defaults.cursor.hidesWhenIdle = true
        defaults.zoomScale = 3
        defaults.export.format = .gif
        defaults.save(store)
        XCTAssertEqual(StudioDefaults.load(store), defaults)
    }

    func testSettingsAddedLaterTakeTheirDefaults() throws {
        // Saved by a version that only knew the background.
        store.set(Data(#"{"background":{"padding":0.1}}"#.utf8), forKey: StudioDefaults.key)
        let loaded = StudioDefaults.load(store)
        XCTAssertEqual(loaded.background.padding, 0.1)
        XCTAssertEqual(loaded.cursor, StudioCursorStyle())
        XCTAssertTrue(loaded.smartZooms)
    }

    func testANewProjectTakesTheDefaults() {
        var defaults = StudioDefaults()
        defaults.background.visible = false
        defaults.cursor.size = 2.5
        defaults.motionBlur = 0
        defaults.keystrokes.position = .top
        defaults.cameraCorner = .topLeft
        defaults.cameraMirrored = false
        defaults.export.codec = .hevc
        store.set(CameraBubble.Shape.square.rawValue, forKey: "cameraShape")
        let project = defaults.project(name: "Demo", created: .now, store: store)
        XCTAssertEqual(project.name, "Demo")
        XCTAssertFalse(project.background.visible)
        XCTAssertEqual(project.cursor.size, 2.5)
        XCTAssertEqual(project.motionBlur, 0)
        XCTAssertEqual(project.keystrokes.position, .top)
        XCTAssertEqual(project.camera.corner, .topLeft)
        XCTAssertFalse(project.camera.mirrored)
        XCTAssertEqual(project.camera.shape, .roundedSquare, "The shape follows the recording bubble")
        XCTAssertEqual(project.export.codec, .hevc)
    }

    private var clicks: StudioEventLog {
        var events = StudioEventLog(width: 1000, height: 600, scale: 2)
        events.cursor = [.init(t: 0, x: 100, y: 100)]
        events.clicks = [.init(t: 2, x: 100, y: 100, button: .left, down: true), .init(t: 2.5, x: 110, y: 100, button: .left, down: true)]
        return events
    }

    func testSmartZoomsUseTheDefaultLevel() throws {
        var defaults = StudioDefaults()
        defaults.zoomScale = 3
        var project = defaults.project(name: "Demo", created: .now, store: store)
        project.addAutoZooms(events: clicks, duration: 10)
        let zoom = try XCTUnwrap(project.zooms.first)
        XCTAssertEqual(zoom.scale, 3)
    }

    func testSmartZoomsCanBeTurnedOff() {
        var defaults = StudioDefaults()
        defaults.smartZooms = false
        var project = defaults.project(name: "Demo", created: .now, store: store)
        project.addAutoZooms(events: clicks, duration: 10)
        XCTAssertTrue(project.zooms.isEmpty)
    }
}
