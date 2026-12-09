import AppKit
import XCTest
@testable import CleanshotZ

final class CaptureModeTests: XCTestCase {
    /// A tall page of random colored bands, so every row is distinct and none is a single color.
    private func page(width: Int = 120, height: Int = 900) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        var generator = SystemRandomNumberGenerator()
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 8) {
                context.setFillColor(CGColor(red: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator),
                                             blue: .random(in: 0...1, using: &generator), alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 8, height: 1))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// The part of the page visible after scrolling down by `offset` rows.
    private func viewport(_ page: CGImage, offset: Int, height: Int = 300) throws -> CGImage {
        try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: offset, width: page.width, height: height)))
    }

    private func rows(_ image: CGImage) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(context.data), count: image.width * 4 * image.height)
    }

    func testStitcherJoinsScrolledFramesIntoThePage() throws {
        let page = try page()
        let stitcher = try XCTUnwrap(ScrollStitcher(first: try viewport(page, offset: 0)))
        XCTAssertFalse(stitcher.add(try viewport(page, offset: 0)), "an unchanged frame adds nothing")
        XCTAssertTrue(stitcher.add(try viewport(page, offset: 120)))
        XCTAssertTrue(stitcher.add(try viewport(page, offset: 350)))
        XCTAssertEqual(stitcher.totalHeight, 650)
        let result = try XCTUnwrap(stitcher.makeImage())
        XCTAssertEqual(try rows(result), try rows(try viewport(page, offset: 0, height: 650)))
    }

    func testStitcherIgnoresFramesWithoutOverlap() throws {
        let page = try page()
        let stitcher = try XCTUnwrap(ScrollStitcher(first: try viewport(page, offset: 0)))
        XCTAssertFalse(stitcher.add(try viewport(page, offset: 600)))
        XCTAssertEqual(stitcher.totalHeight, 300)
    }

    func testRecognizesPrintedText() async throws {
        let size = CGSize(width: 900, height: 160)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSAttributedString(string: "Cleanshot reads this", attributes: [
                .font: NSFont.systemFont(ofSize: 64, weight: .medium), .foregroundColor: NSColor.black,
            ]).draw(at: CGPoint(x: 30, y: 40))
            return true
        }
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let text = try await TextRecognizer.recognize(pixels)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("reads this"), text)
    }
}
