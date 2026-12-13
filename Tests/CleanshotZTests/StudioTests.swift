import AppKit
@testable import CleanshotZ
import XCTest

final class StudioClockTests: XCTestCase {
    /// Two segments: host 100–102 and, after a pause, host 110–113.
    private let clock = StudioClock(segments: [.init(hostStart: 100, duration: 2), .init(hostStart: 110, duration: 3)])

    func testMapsHostTimesAcrossSegments() throws {
        XCTAssertEqual(clock.duration, 5)
        XCTAssertEqual(try XCTUnwrap(clock.videoTime(host: 100)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(clock.videoTime(host: 101.5)), 1.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(clock.videoTime(host: 110)), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(clock.videoTime(host: 112.5)), 4.5, accuracy: 1e-9)
    }

    func testDropsTimesOutsideTheVideo() {
        XCTAssertNil(clock.videoTime(host: 99), "Before the first frame")
        XCTAssertNil(clock.videoTime(host: 105), "While paused")
        XCTAssertNil(clock.videoTime(host: 114), "After the end")
    }

    func testSegmentWithoutAFrameTimeStillTakesItsPlace() throws {
        let clock = StudioClock(segments: [.init(hostStart: .nan, duration: 2), .init(hostStart: 50, duration: 1)])
        XCTAssertNil(clock.videoTime(host: 1))
        XCTAssertEqual(try XCTUnwrap(clock.videoTime(host: 50.5)), 2.5, accuracy: 1e-9)
    }

    func testEventLogMovesOntoTheVideoTimeline() {
        var log = StudioEventLog(width: 800, height: 600, scale: 2)
        log.cursor = [.init(t: 100.5, x: 1, y: 2), .init(t: 105, x: 3, y: 4), .init(t: 111, x: 5, y: 6)]
        log.clicks = [.init(t: 101, x: 1, y: 1, button: .left, down: true), .init(t: 106, x: 1, y: 1, button: .left, down: false)]
        log.keys = [.init(t: 112, label: "⌘C")]
        log.typing = [100.2, 107, 110.5]
        log.cursorImages = ["arrow": .init(width: 16, height: 24, hotspotX: 3, hotspotY: 3),
                            "beam": .init(width: 8, height: 18, hotspotX: 4, hotspotY: 9),
                            "hand": .init(width: 20, height: 20, hotspotX: 6, hotspotY: 1)]
        // The I-beam appears during the pause, so the second segment starts with it.
        log.cursorShapes = [.init(t: 99, id: "arrow"), .init(t: 101, id: "hand"), .init(t: 101.5, id: "arrow"),
                            .init(t: 106, id: "beam")]

        let mapped = log.mapped(by: clock)
        XCTAssertEqual(mapped.cursor.map(\.t), [0.5, 3])
        XCTAssertEqual(mapped.cursor.map(\.x), [1, 5])
        XCTAssertEqual(mapped.clicks.map(\.t), [1])
        XCTAssertEqual(mapped.keys, [.init(t: 4, label: "⌘C")])
        XCTAssertEqual(mapped.typing, [0.2, 2.5], accuracy: 1e-9)
        XCTAssertEqual(mapped.cursorShapes.map(\.id), ["arrow", "hand", "arrow", "beam"])
        XCTAssertEqual(mapped.cursorShapes.map(\.t), [0, 1, 1.5, 2])
        XCTAssertEqual(Set(mapped.cursorImages.keys), ["arrow", "hand", "beam"])
    }

    func testUnusedCursorImagesAreDropped() {
        var log = StudioEventLog(width: 10, height: 10, scale: 1)
        log.cursorImages = ["arrow": .init(width: 1, height: 1, hotspotX: 0, hotspotY: 0),
                            "beam": .init(width: 1, height: 1, hotspotX: 0, hotspotY: 0)]
        log.cursorShapes = [.init(t: 100, id: "arrow"), .init(t: 106, id: "arrow")]
        let mapped = log.mapped(by: StudioClock(segments: [.init(hostStart: 100, duration: 2)]))
        XCTAssertEqual(mapped.cursorShapes, [.init(t: 0, id: "arrow")])
        XCTAssertEqual(Array(mapped.cursorImages.keys), ["arrow"])
    }

    func testEventLogRoundTrips() throws {
        var log = StudioEventLog(width: 1280, height: 720, scale: 2)
        log.cursor = [.init(t: 0.25, x: 10, y: 20)]
        log.windowFrames = [.init(t: 0, x: 5, y: 6, width: 700, height: 500)]
        log.cameraOffset = 0.12
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try StudioLibrary.save(log, to: url)
        XCTAssertEqual(try StudioLibrary.load(StudioEventLog.self, from: url), log)
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}

final class RecordingFormatTests: XCTestCase {
    func testReturnPicksTheFormat() {
        XCTAssertEqual(RecordingFormat(modifiers: [], primary: .video), .video)
        XCTAssertEqual(RecordingFormat(modifiers: .option, primary: .video), .gif)
        XCTAssertEqual(RecordingFormat(modifiers: .command, primary: .video), .studio)
        XCTAssertEqual(RecordingFormat(modifiers: [], primary: .studio), .studio)
        XCTAssertEqual(RecordingFormat(modifiers: .command, primary: .studio), .video)
        XCTAssertEqual(RecordingFormat(modifiers: .option, primary: .studio), .gif)
    }

    func testStudioLink() throws {
        XCTAssertEqual(try Action(url: XCTUnwrap(URL(string: "cleanshotz://record-studio"))), .recordStudio)
    }
}

@MainActor
final class StudioHistoryTests: XCTestCase {
    private var folder: URL!
    private var library: URL!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("studio-tests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("History")
        library = root.appendingPathComponent("Studio")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func project(named name: String) throws -> URL {
        let url = try StudioLibrary.newProject(in: library)
        try Data("video".utf8).write(to: StudioLibrary.screen(url))
        try StudioLibrary.save(StudioProject(name: name, created: .now), to: StudioLibrary.document(url))
        return url
    }

    private func screenshot() throws -> CaptureResult {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try CaptureResult(XCTUnwrap(context.makeImage()))
    }

    private func backdate(_ project: URL, days: Double) throws {
        let date = Date.now.addingTimeInterval(-days * 86400)
        for url in [project, StudioLibrary.document(project)] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    func testStudioEntryPointsAtItsProject() throws {
        let history = CaptureHistory(folder: folder)
        let project = try project(named: "Recording 1")
        history.addStudio(project, thumbnail: nil)
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.kind, .studio)
        XCTAssertEqual(entry.name, "Recording 1")
        XCTAssertEqual(history.url(for: entry), StudioLibrary.screen(project))
        XCTAssertTrue(HistoryModel.Filter.videos.matches(entry))
        XCTAssertEqual(CaptureHistory(folder: folder).entries, history.entries)

        history.remove(entry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path), "The entry owns its project")
    }

    func testCaptureLimitAndClearLeaveProjectsAlone() throws {
        let history = CaptureHistory(folder: folder)
        try history.add(.screenshot(screenshot()))
        let project = try project(named: "Studio")
        history.addStudio(project, thumbnail: nil)

        history.prune(keepingDays: 1, now: .now.addingTimeInterval(86400 * 30))
        XCTAssertEqual(history.entries.map(\.kind), [.studio])
        try history.add(.screenshot(screenshot()))
        history.clear()
        XCTAssertEqual(history.entries.map(\.kind), [.studio])
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
    }

    func testStudioLimitCountsFromTheLastEdit() throws {
        let history = CaptureHistory(folder: folder)
        let stale = try project(named: "Stale"), edited = try project(named: "Edited"), open = try project(named: "Open")
        for url in [stale, edited, open] { history.addStudio(url, thumbnail: nil) }
        try history.add(.screenshot(screenshot()))
        let later = Date.now.addingTimeInterval(86400 * 8)
        try backdate(stale, days: 0)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: StudioLibrary.document(edited).path)

        history.pruneStudio(keepingDays: 0, keeping: [], library: library, now: later.addingTimeInterval(86400 * 365))
        XCTAssertEqual(history.studioEntries.count, 3, "Zero keeps everything")

        history.pruneStudio(keepingDays: 7, keeping: [open.path], library: library, now: later)
        XCTAssertEqual(Set(history.studioEntries.compactMap(\.project)), [edited.path, open.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertEqual(history.entries.filter { $0.kind == .screenshot }.count, 1, "Captures follow their own limit")
    }

    func testStudioLimitRemovesOldFoldersWithoutAnEntry() throws {
        let history = CaptureHistory(folder: folder)
        let orphan = try project(named: "Orphan"), fresh = try project(named: "Fresh")
        try backdate(orphan, days: 10)
        history.pruneStudio(keepingDays: 7, library: library)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testClearStudioKeepsOpenProjects() throws {
        let history = CaptureHistory(folder: folder)
        let first = try project(named: "One"), second = try project(named: "Two")
        history.addStudio(first, thumbnail: nil)
        history.addStudio(second, thumbnail: nil)
        history.clearStudio(keeping: [second.path])
        XCTAssertEqual(history.studioEntries.compactMap(\.project), [second.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    }
}
