import AppKit
@testable import CleanshotZ
import ImageIO
import XCTest

final class PreviewActionTests: XCTestCase {
    /// A 4×2 white image with a red top-left pixel.
    private func marked() throws -> CaptureResult {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
        return try CaptureResult(XCTUnwrap(context.makeImage()))
    }

    private func pixel(_ result: CaptureResult, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result.data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let offset = (y * image.width + x) * 4 // Row 0 is the top row in memory.
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }

    func testRotateLeftTurnsCounterclockwise() throws {
        let original = try marked()
        XCTAssertTrue(try pixel(original, x: 0, y: 0) == (255, 0, 0))
        let rotated = try original.rotatedLeft()
        XCTAssertEqual(rotated.size, CGSize(width: 2, height: 4))
        XCTAssertEqual(rotated.filename, original.filename)
        // The top-left corner moves to the bottom-left.
        XCTAssertTrue(try pixel(rotated, x: 0, y: 3) == (255, 0, 0))
        XCTAssertTrue(try pixel(rotated, x: 0, y: 0) == (255, 255, 255))
    }

    func testTemporaryFileWritesOnce() throws {
        let result = try marked()
        let url = try result.temporaryFile()
        XCTAssertEqual(url.lastPathComponent, result.filename)
        XCTAssertEqual(try Data(contentsOf: url), result.data)
        XCTAssertEqual(try result.temporaryFile(), url)
    }

    func testSaveReusesItsOwnFileAndKeepsOthers() throws {
        let result = try marked()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("save-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try result.save(in: folder)
        XCTAssertEqual(first.lastPathComponent, result.filename)
        XCTAssertEqual(try result.save(in: folder), first, "Saving the same capture again reuses its file")

        try Data([1, 2, 3]).write(to: first)
        let second = try result.save(in: folder)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(try Data(contentsOf: first), Data([1, 2, 3]), "A different file with the name is kept")
        XCTAssertEqual(try Data(contentsOf: second), result.data)
    }
}
