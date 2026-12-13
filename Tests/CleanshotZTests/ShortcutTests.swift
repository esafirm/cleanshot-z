import Carbon
@testable import CleanshotZ
import XCTest

final class ShortcutTests: XCTestCase {
    func testMissingSystemEntriesCountAsEnabledDefaults() {
        let conflicts = SystemScreenshotShortcuts.conflicts(with: Shortcut.defaults, in: [:])
        XCTAssertEqual(conflicts, [.area, .fullscreen, .picker])
    }

    func testDisabledOrRemappedSystemShortcutsDontConflict() {
        let off: [String: Any] = ["enabled": false]
        let entries: [String: Any] = [
            "28": off, "29": off, "31": off,
            // ⌘⇧4 moved to ⌥⌘4, so the app's ⌘⇧4 is free.
            "30": ["enabled": true, "value": ["type": "standard", "parameters": [52, 21, 0x80000 | 0x100000]]],
            "184": ["enabled": true, "value": ["type": "standard", "parameters": [53, 23, 0x20000 | 0x100000]]],
        ]
        XCTAssertEqual(SystemScreenshotShortcuts.conflicts(with: Shortcut.defaults, in: entries), [.picker])
        let optionCommand4 = Shortcut(key: 21, modifiers: UInt32(cmdKey | optionKey), label: "4")
        XCTAssertEqual(SystemScreenshotShortcuts.conflicts(with: [.area: optionCommand4], in: entries), [.area])
    }

    func testLinksMapToGlobalActions() throws {
        XCTAssertEqual(try Action(url: XCTUnwrap(URL(string: "cleanshotz://capture-area"))), .area)
        XCTAssertEqual(try Action(url: XCTUnwrap(URL(string: "CleanshotZ://Record-Screen"))), .record)
        XCTAssertEqual(try Action(url: XCTUnwrap(URL(string: "cleanshotz://all-in-one?x=1"))), .picker)
        for action in Action.globalActions {
            XCTAssertEqual(action.urlName.flatMap { Action(url: URL(string: "cleanshotz://\($0)")!) }, action)
        }
    }

    func testLinksRejectOtherSchemesAndPreviewActions() throws {
        XCTAssertNil(try Action(url: XCTUnwrap(URL(string: "cleanshot://capture-area"))))
        XCTAssertNil(try Action(url: XCTUnwrap(URL(string: "cleanshotz://copy"))))
        XCTAssertNil(try Action(url: XCTUnwrap(URL(string: "cleanshotz://nope"))))
    }
}
