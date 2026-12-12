import AppKit
import Carbon
import XCTest
@testable import CleanshotZ

final class FileNamePatternTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    // 2026-03-04 05:06:07 UTC
    private let date = Date(timeIntervalSince1970: 1_772_600_767)

    func testStandardPatternReadsLikeMacOS() {
        XCTAssertEqual(FileNamePattern.name(FileNamePattern.standard, type: "Screenshot", date: date, timeZone: utc),
                       "Screenshot 2026-03-04 at 05.06.07")
    }

    func testEveryTokenIsReplaced() {
        let pattern = FileNamePattern.tokens.map(\.token).joined(separator: "_")
        XCTAssertEqual(FileNamePattern.name(pattern, type: "Recording", date: date, timeZone: utc),
                       "Recording_2026-03-04_05.06.07_2026_03_04_05_06_07")
    }

    func testCharactersThatBreakFileNamesAreReplaced() {
        XCTAssertEqual(FileNamePattern.name("..shots/{hour}:{minute}", type: "Screenshot", date: date, timeZone: utc),
                       "shots-05.06")
    }

    func testEmptyPatternFallsBackToStandard() {
        XCTAssertEqual(FileNamePattern.name("  ", type: "Screenshot", date: date, timeZone: utc),
                       "Screenshot 2026-03-04 at 05.06.07")
    }

    func testAvailableFileNumbersTakenNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(availableFile("Clip.mp4", in: folder).lastPathComponent, "Clip.mp4")
        try Data().write(to: folder.appendingPathComponent("Clip.mp4"))
        XCTAssertEqual(availableFile("Clip.mp4", in: folder).lastPathComponent, "Clip 2.mp4")
    }
}
