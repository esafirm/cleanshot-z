import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum CaptureError: LocalizedError {
    case noDisplay, emptyImage, clipboard, emptyRecording

    var errorDescription: String? {
        switch self {
        case .noDisplay: "The display is no longer available."
        case .emptyImage: "The image could not be read or encoded."
        case .clipboard: "The screenshot could not be copied."
        case .emptyRecording: "The recording ended before a video could be saved."
        }
    }
}

struct CaptureResult: Identifiable {
    let id = UUID()
    /// Encoded image: PNG from a capture, JPEG after compression, or a GIF or file restored from history.
    let data: Data
    let type: UTType
    let image: NSImage
    let size: CGSize
    let filename: String
    /// Where the capture already lives on disk, for GIF recordings.
    var fileURL: URL?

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

/// A file name for a new capture, from the pattern in Settings → General. `name` is the capture type,
/// such as Screenshot or Recording.
func captureFilename(_ name: String, extension fileExtension: String) -> String {
    "\(FileNamePattern.name(FileNamePattern.current, type: name, date: .now)).\(fileExtension)"
}

/// `filename` in `folder`, numbered like "Recording 2.mp4" when that name is taken.
func availableFile(_ filename: String, in folder: URL) -> URL {
    let first = folder.appendingPathComponent(filename)
    let base = first.deletingPathExtension().lastPathComponent, ext = first.pathExtension
    var url = first, number = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
        number += 1
    }
    return url
}

/// How new captures are named. Tokens in braces are replaced with the capture's type and time.
enum FileNamePattern {
    static let defaultsKey = "fileNamePattern"
    static let standard = "{type} {date} at {time}"
    static let tokens: [(token: String, example: String)] = [
        ("{type}", "Screenshot"), ("{date}", "2026-12-31"), ("{time}", "14.05.09"), ("{year}", "2026"),
        ("{month}", "12"), ("{day}", "31"), ("{hour}", "14"), ("{minute}", "05"), ("{second}", "09"),
    ]

    static var current: String { UserDefaults.standard.string(forKey: defaultsKey) ?? standard }

    /// The name without an extension. Characters that can't be in a file name are replaced, and an
    /// empty result falls back to the standard pattern.
    static func name(_ pattern: String, type: String, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func padded(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        let year = String(parts.year ?? 0), month = padded(parts.month), day = padded(parts.day)
        let hour = padded(parts.hour), minute = padded(parts.minute), second = padded(parts.second)
        let values = [
            "{type}": type, "{date}": "\(year)-\(month)-\(day)", "{time}": "\(hour).\(minute).\(second)",
            "{year}": year, "{month}": month, "{day}": day, "{hour}": hour, "{minute}": minute, "{second}": second,
        ]
        var name = pattern
        for (token, value) in values { name = name.replacingOccurrences(of: token, with: value) }
        // "/" separates folders and Finder shows ":" as "/". A leading dot would hide the file.
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "." }.prefix(200))
        guard !name.isEmpty else { return pattern == standard ? type : self.name(standard, type: type, date: date, timeZone: timeZone) }
        return name
    }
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
        try CaptureResult(await image(source))
    }

    static func image(_ source: CaptureSource) async throws -> CGImage {
        let (filter, config) = try await configuration(for: source)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Notification banners are drawn by this app, so leaving it out keeps them out of a display capture.
    static let notificationCenterBundleID = "com.apple.notificationcenterui"

    static func configuration(for source: CaptureSource, hidingNotifications: Bool = false) async throws -> (SCContentFilter, SCStreamConfiguration) {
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
            let selfApps = content.applications.filter {
                $0.processID == ProcessInfo.processInfo.processIdentifier
                    || (hidingNotifications && $0.bundleIdentifier == notificationCenterBundleID)
            }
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
