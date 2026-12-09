import AppKit
import Carbon
import XCTest
@testable import CleanshotZ

final class CaptureTests: XCTestCase {
    func testSelectionClampsReverseDragToDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let rect = selectionRect(from: CGPoint(x: 70.1, y: 40.1),
                                 to: CGPoint(x: -5, y: 15.3), in: bounds)
        XCTAssertEqual(rect, CGRect(x: 0, y: 15, width: 71, height: 26))
    }

    func testCaptureProducesFullResolutionPNG() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let result = try CaptureResult(XCTUnwrap(context.makeImage()))
        XCTAssertEqual(result.size, CGSize(width: 24, height: 16))
        XCTAssertEqual(Array(result.data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertTrue(result.filename.hasSuffix(".png"))
    }

    func testSavedShortcutBindingsRoundTripWithoutRestoringClearedActions() throws {
        var bindings = Shortcut.defaults
        bindings.removeValue(forKey: .window)
        bindings.removeValue(forKey: .copy)
        let encoded = try JSONEncoder().encode(bindings)
        let decoded = try JSONDecoder().decode([Action: Shortcut].self, from: encoded)
        XCTAssertEqual(decoded, bindings)
        XCTAssertNil(decoded[.copy])
        XCTAssertEqual(decoded[.fullscreen]?.glyphs, "⇧⌘3")
        XCTAssertEqual(decoded[.area]?.glyphs, "⇧⌘4")
        XCTAssertEqual(decoded[.picker]?.glyphs, "⇧⌘5")
        XCTAssertEqual(decoded[.record]?.glyphs, "⇧⌘2")
        XCTAssertNil(decoded[.showPreview])
        XCTAssertTrue(Action.globalActions.contains(.showPreview))
    }

    func testMenuEquivalentMatchesLetterModifiersAndSpecialKeys() {
        let letter = Shortcut(key: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | optionKey), label: "P")
        XCTAssertEqual(letter.menuEquivalent, "p")
        XCTAssertEqual(letter.eventModifiers, [.command, .option])
        XCTAssertEqual(Shortcut(key: UInt32(kVK_F5), modifiers: 0, label: "F5").menuEquivalent,
                       String(UnicodeScalar(NSF5FunctionKey)!))
        XCTAssertEqual(Shortcut(key: UInt32(kVK_LeftArrow), modifiers: UInt32(cmdKey), label: "←").menuEquivalent,
                       String(UnicodeScalar(NSLeftArrowFunctionKey)!))
    }
}
