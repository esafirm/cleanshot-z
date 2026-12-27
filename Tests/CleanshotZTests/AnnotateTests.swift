import AppKit
@testable import CleanshotZ
import XCTest

@MainActor
final class AnnotateTests: XCTestCase {
    fileprivate func blankImage(width: Int = 200, height: Int = 100) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testRenderKeepsSizeAndDrawsAnnotations() throws {
        let document = try AnnotationDocument(image: blankImage())
        let plain = try XCTUnwrap(document.render())
        document.add(Annotation(shape: .rectangle(CGRect(x: 20, y: 20, width: 60, height: 40), filled: true),
                                color: AnnotationDocument.palette[0], width: 4))
        let marked = try XCTUnwrap(document.render())
        let result = try CaptureResult(png: marked)
        XCTAssertEqual(result.size, CGSize(width: 200, height: 100))
        XCTAssertNotEqual(plain, marked)
    }

    func testUndoAndRedoRestoreAnnotations() throws {
        let document = try AnnotationDocument(image: blankImage())
        document.add(Annotation(shape: .line(.zero, CGPoint(x: 50, y: 50)), color: .red, width: 4))
        document.add(Annotation(shape: .counter(document.nextCounter, CGPoint(x: 10, y: 10)), color: .red, width: 4))
        XCTAssertEqual(document.nextCounter, 2)
        document.undo()
        XCTAssertEqual(document.annotations.count, 1)
        document.redo()
        XCTAssertEqual(document.annotations.count, 2)
        document.undo()
        document.undo()
        XCTAssertTrue(document.annotations.isEmpty)
        XCTAssertFalse(document.canUndo)
    }

    func testOutlineShapesOnlyHitNearTheirEdge() {
        let rect = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 100), filled: false), color: .red, width: 4)
        XCTAssertTrue(rect.contains(CGPoint(x: 1, y: 50), tolerance: 3))
        XCTAssertFalse(rect.contains(CGPoint(x: 50, y: 50), tolerance: 3))
        let arrow = Annotation(shape: .arrow(.zero, CGPoint(x: 100, y: 0)), color: .red, width: 4)
        XCTAssertTrue(arrow.contains(CGPoint(x: 50, y: 3), tolerance: 3))
        XCTAssertFalse(arrow.contains(CGPoint(x: 50, y: 20), tolerance: 3))
    }

    func testMovingShiftsEveryPoint() {
        var pen = Annotation(shape: .pen([.zero, CGPoint(x: 10, y: 10)]), color: .red, width: 4)
        pen.move(by: CGVector(dx: 5, dy: -5))
        XCTAssertEqual(pen.shape, .pen([CGPoint(x: 5, y: -5), CGPoint(x: 15, y: 5)]))
    }
}

@MainActor
final class CropTests: XCTestCase {
    func testCropExportsOnlyTheCroppedAreaAndCanBeUndone() throws {
        let context = try XCTUnwrap(try CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let document = try AnnotationDocument(image: XCTUnwrap(context.makeImage()))
        document.tool = .crop
        XCTAssertEqual(document.cropDraft, document.fullRect)
        document.cropDraft = CGRect(x: 10.4, y: 20, width: 50, height: 30)
        document.finishCrop()
        XCTAssertEqual(document.tool, .arrow)
        XCTAssertEqual(try CaptureResult(png: XCTUnwrap(document.render())).size, CGSize(width: 51, height: 30))
        document.undo()
        XCTAssertNil(document.crop)
        XCTAssertEqual(try CaptureResult(png: XCTUnwrap(document.render())).size, CGSize(width: 200, height: 100))
    }

    func testCancelKeepsThePreviousCrop() throws {
        let context = try XCTUnwrap(try CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let document = try AnnotationDocument(image: XCTUnwrap(context.makeImage()))
        document.tool = .crop
        document.cropDraft = CGRect(x: 0, y: 0, width: 20, height: 20)
        document.cancelCrop()
        XCTAssertNil(document.crop)
        XCTAssertNil(document.cropDraft)
    }
}

@MainActor
final class BackgroundTests: XCTestCase {
    private func blankImage() throws -> CGImage { try AnnotateTests().blankImage() }

    func testPreviewDownscalesOnlyLargeImages() throws {
        let small = try AnnotateTests().blankImage(width: 200, height: 100)
        XCTAssertIdentical(AnnotationDocument.downscaled(small, maxPixels: 300), small)
        let large = try AnnotateTests().blankImage(width: 6000, height: 3000)
        let preview = AnnotationDocument.downscaled(large, maxPixels: 3000)
        XCTAssertEqual(preview.width, 3000)
        XCTAssertEqual(preview.height, 1500)
    }

    func testBackgroundPadsAndAppliesAspect() throws {
        let document = try AnnotationDocument(image: blankImage())
        var style = BackgroundStyle()
        style.padding = 0.1
        document.background = style
        XCTAssertEqual(try CaptureResult(png: XCTUnwrap(document.render())).size, CGSize(width: 240, height: 140))
        style.aspect = 1
        document.background = style
        XCTAssertEqual(try CaptureResult(png: XCTUnwrap(document.render())).size, CGSize(width: 240, height: 240))
        document.background = nil
        XCTAssertEqual(try CaptureResult(png: XCTUnwrap(document.render())).size, CGSize(width: 200, height: 100))
    }

    func testEffectsChangeTheRender() throws {
        let document = try AnnotationDocument(image: blankImage())
        let plain = try XCTUnwrap(document.render())
        document.add(Annotation(shape: .spotlight(CGRect(x: 20, y: 20, width: 60, height: 40)), color: .red, width: 4))
        XCTAssertFalse(document.annotations[0].isEffect)
        XCTAssertTrue(Annotation(shape: .blur(.zero), color: .red, width: 4).isEffect)
        XCTAssertNotEqual(plain, try XCTUnwrap(document.render()))
    }

    func testColorConversions() throws {
        let blue = try XCTUnwrap(HSBA.fromHex("#007AFF", alpha: 1))
        XCTAssertEqual(blue.hex, "007AFF")
        XCTAssertTrue(blue.rgb == (0, 122, 255))
        XCTAssertEqual(HSBA.fromRGB(300, -4, 10, alpha: 0.5).hex, "FF000A")
        XCTAssertNil(HSBA.fromHex("12345", alpha: 1))
    }
}

// MARK: - Saving

extension AnnotateTests {
    private func line(to x: CGFloat) -> Annotation {
        Annotation(shape: .line(.zero, CGPoint(x: x, y: 50)), color: .red, width: 4)
    }

    private func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    func testSaveKeepsAnnotateOpenAndTheImage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let annotator = try XCTUnwrap(AnnotateWindow(result: CaptureResult(blankImage()), folder: folder, reduction: 0.5))
        var saves: [URL] = [], outcome: AnnotateWindow.Outcome?
        annotator.onSave = { saves.append($0) }
        annotator.onFinish = { outcome = $0 }

        annotator.document.add(line(to: 50))
        annotator.save()
        XCTAssertNil(outcome, "Saving leaves the editor open")
        annotator.document.add(line(to: 90))
        annotator.save()
        XCTAssertEqual(saves.count, 2)
        XCTAssertEqual(saves.first, saves.last, "Saving again updates the same file")
        XCTAssertEqual(try files(in: folder).count, 1)

        annotator.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        guard case let .closed(edited?) = outcome else { return XCTFail("Closing hands the image back") }
        XCTAssertEqual(edited.fileURL, saves.last)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(edited.fileURL)), edited.data)
    }

    func testEditsAfterASaveComeBackUnsaved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let annotator = try XCTUnwrap(AnnotateWindow(result: CaptureResult(blankImage()), folder: folder, reduction: 0.5))
        var url: URL?, outcome: AnnotateWindow.Outcome?
        annotator.onSave = { url = $0 }
        annotator.onFinish = { outcome = $0 }
        annotator.document.add(line(to: 50))
        annotator.save()

        // Another app changed the file, so the next save leaves it alone.
        let first = try XCTUnwrap(url)
        try Data([1, 2, 3]).write(to: first)
        annotator.document.add(line(to: 70))
        annotator.save()
        XCTAssertNotEqual(url, first)
        XCTAssertEqual(try Data(contentsOf: first), Data([1, 2, 3]))

        annotator.document.add(line(to: 90))
        annotator.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        guard case let .closed(edited?) = outcome else { return XCTFail("Closing hands the image back") }
        XCTAssertNil(edited.fileURL)
    }
}
