import AppKit
import Carbon
@testable import CleanshotZ
import XCTest

final class FileNamePatternTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-03-04 05:06:07 UTC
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

final class KeystrokeTests: XCTestCase {
    private func stroke(_ keyCode: Int, _ characters: String?, base: String? = nil,
                        _ modifiers: NSEvent.ModifierFlags = [], mode: KeystrokeMode = .all) -> Keystroke? {
        Keystroke(keyCode: keyCode, characters: characters, baseCharacters: base ?? characters,
                  modifiers: modifiers, mode: mode)
    }

    func testShortcutsUseMenuSymbolOrderAndTheUnshiftedKey() {
        XCTAssertEqual(stroke(kVK_ANSI_4, "$", base: "4", [.command, .shift])?.label, "⇧⌘4")
        XCTAssertEqual(stroke(kVK_ANSI_A, "å", base: "a", [.option, .control])?.label, "⌃⌥A")
        XCTAssertEqual(stroke(kVK_Tab, "\t", [.command])?.label, "⌘⇥")
    }

    func testTypingIsShownOnlyForAllKeys() {
        XCTAssertEqual(stroke(kVK_ANSI_A, "A", base: "a", [.shift]), Keystroke(label: "A", isTyping: true))
        XCTAssertNil(stroke(kVK_ANSI_A, "a", mode: .shortcuts))
        XCTAssertEqual(stroke(kVK_ANSI_C, "c", base: "c", [.command], mode: .shortcuts)?.label, "⌘C")
        XCTAssertNil(stroke(kVK_ANSI_C, "c", base: "c", [.command], mode: .off))
    }

    func testNamedKeysAndControlCharacters() {
        XCTAssertEqual(stroke(kVK_Return, "\r"), Keystroke(label: "↩", isTyping: false))
        XCTAssertEqual(stroke(kVK_Space, " "), Keystroke(label: " ", isTyping: true))
        XCTAssertNil(stroke(kVK_ANSI_A, "\u{1}"))
    }

    @MainActor
    func testTypedCharactersRunTogetherUntilAShortcut() {
        let model = KeystrokeModel()
        model.add(Keystroke(label: " ", isTyping: true))
        XCTAssertEqual(model.text, "␣")
        model.add(Keystroke(label: "h", isTyping: true))
        model.add(Keystroke(label: "i", isTyping: true))
        XCTAssertEqual(model.text, "␣hi")
        model.add(Keystroke(label: "⌘S", isTyping: false))
        XCTAssertEqual(model.text, "⌘S")
        model.add(Keystroke(label: "a", isTyping: true))
        XCTAssertEqual(model.text, "a")
    }
}
