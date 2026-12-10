import AppKit
import XCTest
@testable import CleanshotZ

@MainActor
final class HistoryTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-tests-\(UUID().uuidString)")
    }

    private func capture() throws -> CaptureResult {
        let context = try XCTUnwrap(CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.orange.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        return try CaptureResult(XCTUnwrap(context.makeImage()))
    }

    func testAddPersistsAndReloads() throws {
        let history = CaptureHistory(folder: folder)
        let result = try capture()
        history.add(.screenshot(result))
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.kind, .screenshot)
        XCTAssertEqual(entry.name, result.filename)
        XCTAssertEqual(entry.width, 30)
        XCTAssertEqual(try Data(contentsOf: history.url(for: entry)), result.data)
        XCTAssertNotNil(history.thumbnail(for: entry))

        let reloaded = CaptureHistory(folder: folder)
        XCTAssertEqual(reloaded.entries, history.entries)
    }

    func testRemoveAndPrune() throws {
        let history = CaptureHistory(folder: folder)
        history.add(.screenshot(try capture()))
        history.add(.screenshot(try capture()))
        XCTAssertEqual(history.entries.count, 2)
        let first = history.entries[0]
        history.remove(first)
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.url(for: first).path))

        history.prune(keepingDays: 0, now: .now.addingTimeInterval(86400 * 365))
        XCTAssertEqual(history.entries.count, 1, "Zero keeps everything")
        history.prune(keepingDays: 7, now: .now.addingTimeInterval(86400 * 8))
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testModelFiltersAndMoves() throws {
        let history = CaptureHistory(folder: folder)
        history.add(.screenshot(try capture()))
        history.add(.screenshot(try capture()))
        let model = HistoryModel(history: history)
        XCTAssertEqual(model.selection, history.entries[0].id)
        model.move(by: 1)
        XCTAssertEqual(model.selection, history.entries[1].id)
        model.move(by: 5)
        XCTAssertEqual(model.selection, history.entries[1].id)
        model.filter = .videos
        XCTAssertTrue(model.visible.isEmpty)
        XCTAssertNil(model.selection)
        model.cycleFilter()
        XCTAssertEqual(model.filter, .gifs)
        model.cycleFilter()
        XCTAssertEqual(model.filter, .all)
        model.deleteSelected()
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(model.selection, history.entries[0].id)
    }

    func testLinkedVideoKeepsOriginalFile() throws {
        let history = CaptureHistory(folder: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let video = folder.appendingPathComponent("outside.mp4")
        try Data([1, 2, 3]).write(to: video)
        XCTAssertTrue(CaptureHistory.sameVolume(video, folder))

        history.addVideo(at: video, thumbnail: nil, copy: false)
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(history.url(for: entry).path, video.path)
        XCTAssertEqual(CaptureHistory(folder: folder).entries, history.entries)

        // An unplugged drive keeps the entry, so it works again once the drive is back.
        let moved = folder.appendingPathComponent("moved.mp4")
        try FileManager.default.moveItem(at: video, to: moved)
        XCTAssertEqual(CaptureHistory(folder: folder).entries, history.entries)
        try FileManager.default.moveItem(at: moved, to: video)

        history.remove(entry)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path), "The user's own file stays")
    }
}
