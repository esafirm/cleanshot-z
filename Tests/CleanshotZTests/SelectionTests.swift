import XCTest
@testable import CleanshotZ

@MainActor
final class SelectionTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    func testAspectLockKeepsTheShorterSideAndDragDirection() {
        let rect = Selection.dragRect(from: CGPoint(x: 500, y: 400), to: CGPoint(x: 300, y: 350),
                                      aspect: 2, fromCenter: false, in: bounds)
        XCTAssertEqual(rect, CGRect(x: 400, y: 350, width: 100, height: 50))
    }

    func testOptionDrawsFromTheCenter() {
        let rect = Selection.dragRect(from: CGPoint(x: 500, y: 400), to: CGPoint(x: 560, y: 430),
                                      aspect: nil, fromCenter: true, in: bounds)
        XCTAssertEqual(rect, CGRect(x: 440, y: 370, width: 120, height: 60))
    }

    func testDragIsClippedToTheDisplay() {
        let rect = Selection.dragRect(from: CGPoint(x: 900, y: 700), to: CGPoint(x: 1200, y: 900),
                                      aspect: nil, fromCenter: false, in: bounds)
        XCTAssertEqual(rect, CGRect(x: 900, y: 700, width: 100, height: 100))
    }

    func testFixedSizeStaysOnScreen() {
        let rect = Selection.fixedRect(CGSize(width: 400, height: 300), at: CGPoint(x: 980, y: 20), in: bounds)
        XCTAssertEqual(rect, CGRect(x: 600, y: 0, width: 400, height: 300))
    }
}
