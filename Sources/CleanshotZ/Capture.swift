import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum CaptureError: LocalizedError {
    case noDisplay, emptyImage, clipboard, emptyRecording, selectionFailed

    var errorDescription: String? {
        switch self {
        case .noDisplay: "The display is no longer available."
        case .emptyImage: "The screenshot could not be encoded as PNG."
        case .clipboard: "The screenshot could not be copied."
        case .emptyRecording: "The recording ended before a video could be saved."
        case .selectionFailed: "macOS couldn’t complete the selection."
        }
    }
}

struct CaptureResult: Identifiable {
    let id = UUID()
    /// Encoded image: PNG from a capture, JPEG after compression.
    let data: Data
    let type: UTType
    let image: NSImage
    let size: CGSize
    let filename: String

    var pasteboardType: NSPasteboard.PasteboardType { .init(type.identifier) }

    init(_ pixels: CGImage) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CaptureError.emptyImage
        }
        CGImageDestinationAddImage(destination, pixels, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.emptyImage }
        try self.init(png: data as Data)
    }

    init(png: Data) throws {
        try self.init(data: png, type: .png, filename: captureFilename("Screenshot", extension: "png"))
    }

    init(data: Data, type: UTType, filename: String) throws {
        guard let image = NSImage(data: data), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw CaptureError.emptyImage
        }
        self.data = data
        self.type = type
        self.image = image
        size = CGSize(width: width, height: height)
        self.filename = filename
    }
}

func captureFilename(_ name: String, extension fileExtension: String) -> String {
    let date = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)
        .time(includingFractionalSeconds: true).timeSeparator(.omitted).timeZone(separator: .omitted))
    return "\(name) \(date).\(fileExtension)"
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static var atPointer: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(pointer) } ?? main
    }
}

enum CaptureSource {
    case display(CGDirectDisplayID, CGRect?)
    case window(SCWindow)
}

@MainActor
enum ScreenCapture {
    /// The app's own windows that captures should still include, like the camera bubble.
    static var includedWindowIDs: Set<CGWindowID> = []

    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func capture(_ source: CaptureSource) async throws -> CaptureResult {
        let (filter, config) = try await configuration(for: source)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return try CaptureResult(image)
    }

    static func selectScreenshot(window: Bool) async throws -> CaptureResult? {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let path = folder.appendingPathComponent("Capture.png")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-i", "-x", "-o", "-t", "png", "-J", window ? "window" : "selection", path.path]
        let diagnostics = Pipe()
        capture.standardError = diagnostics
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                capture.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try Task.checkCancellation()
                    try capture.run()
                    if Task.isCancelled, capture.isRunning { capture.terminate() }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if capture.isRunning { capture.terminate() }
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: path.path) {
            return try CaptureResult(png: Data(contentsOf: path))
        }
        if status != 0, !diagnostics.fileHandleForReading.readDataToEndOfFile().isEmpty {
            throw CaptureError.selectionFailed
        }
        return nil
    }

    static func configuration(for source: CaptureSource) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        config.showsCursor = false
        let size: CGSize

        switch source {
        case let .display(id, region):
            let content = try await content()
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw CaptureError.noDisplay
            }
            let selfApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let included = content.windows.filter { includedWindowIDs.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingApplications: selfApps, exceptingWindows: included)
            if let region { config.sourceRect = region }
            size = region?.size ?? filter.contentRect.size
        case let .window(window):
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
            size = filter.contentRect.size
        }
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        return (filter, config)
    }
}

func selectionRect(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect {
    CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
           width: abs(start.x - end.x), height: abs(start.y - end.y))
        .integral.intersection(bounds)
}
