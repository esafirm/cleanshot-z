import AppKit

/// The edits of a Studio recording, saved as `project.json`. The files of the recording are never changed,
/// so every edit can be undone or changed again later.
struct StudioProject: Codable, Equatable {
    static let currentVersion = 3

    var version = currentVersion
    var name: String
    var created: Date
    /// Kept parts of `screen.mp4`, in order. Empty keeps the whole recording.
    var clips: [StudioClip] = []
    var cursor = StudioCursorStyle()
    var background = StudioBackground()
    /// Zoomed parts, in seconds of `screen.mp4` so cutting a clip carries them along.
    var zooms: [StudioZoom] = []
    /// Set once the automatic zooms were added, so they are added only once.
    var autoZoomed = false
    /// The zoom level of new Smart Zooms.
    var autoZoomScale = StudioZoom.defaultScale
    var keystrokes = StudioKeystrokeStyle()
    var camera = StudioCameraStyle()
    /// 0 is off, 1 is the most blur on zoom moves and a fast cursor.
    var motionBlur = 0.5
    var export = StudioExportSettings()
}

/// A zoomed part of the recording, Smart Zoom style. Times are in seconds of `screen.mp4`.
struct StudioZoom: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    /// How far it zooms in, 1.25 to 4.
    var scale = Self.defaultScale
    /// Follows the cursor while zoomed, else stays where the cursor was when the zoom started.
    var follows = true
    /// Added from clicks and typing rather than by hand. Regenerating replaces only these.
    var auto = false

    static let defaultScale = 2.0
    static let scales = 1.25...4.0
    /// Shortest zoom, in seconds.
    static let minimumLength = 1.0
    /// Length of a zoom added by hand, in seconds.
    static let addedLength = 2.5

    var duration: Double { end - start }
}

/// A kept part of the raw recording, in seconds of `screen.mp4`.
struct StudioClip: Codable, Equatable {
    var start: Double
    var end: Double

    var duration: Double { end - start }
}

struct StudioColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent)
    }

    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

/// The cursor drawn from the event log.
struct StudioCursorStyle: Codable, Equatable {
    enum ClickStyle: String, Codable, CaseIterable {
        // Saved projects store "none", so the case keeps its name.
        // swiftlint:disable:next discouraged_none_name
        case none, ring, filled
    }

    var visible = true
    /// Times the cursor's size on screen.
    var size = 1.5
    var clickStyle = ClickStyle.ring
    var clickColor = StudioColor(red: 0, green: 0.48, blue: 1)
    /// Times the default click size.
    var clickSize = 1.0
    /// How much the cursor path is smoothed, from 0 (as recorded) to 1.
    var smoothing = 0.5
    /// Fades the cursor out after it rests for a while.
    var hidesWhenIdle = false
}

/// The shortcut keys pressed while recording, shown as a label over the video.
struct StudioKeystrokeStyle: Codable, Equatable {
    enum Position: String, Codable, CaseIterable {
        case bottom, top
        var label: String { rawValue.capitalized }
    }

    enum Size: String, Codable, CaseIterable {
        case small, medium, large
        var label: String { rawValue.capitalized }
        var factor: Double { switch self { case .small: 0.75; case .medium: 1; case .large: 1.35 } }
    }

    var visible = true
    var position = Position.bottom
    var size = Size.medium
    /// White text on a dark label, else dark text on a light one.
    var dark = true
}

/// The camera, drawn from `camera.mov` over the video.
struct StudioCameraStyle: Codable, Equatable {
    enum Shape: String, Codable, CaseIterable {
        case circle, roundedSquare, rectangle
        var label: String {
            switch self {
            case .circle: "Circle"
            case .roundedSquare: "Square"
            case .rectangle: "Rectangle"
            }
        }
    }

    enum Size: String, Codable, CaseIterable {
        case small, medium, large
        var label: String { rawValue.capitalized }
        /// Height as a share of the video's shorter side.
        var share: Double { switch self { case .small: 0.2; case .medium: 0.28; case .large: 0.38 } }
    }

    enum Corner: String, Codable, CaseIterable {
        case bottomRight, bottomLeft, topRight, topLeft
        var label: String {
            switch self {
            case .bottomRight: "Bottom Right"
            case .bottomLeft: "Bottom Left"
            case .topRight: "Top Right"
            case .topLeft: "Top Left"
            }
        }
    }

    var visible = true
    var shape = Shape.circle
    var size = Size.medium
    var corner = Corner.bottomRight
    /// Flipped like a mirror, the way the camera bubble showed it while recording.
    var mirrored = true
}

/// The canvas around the screen.
struct StudioBackground: Codable, Equatable {
    enum Aspect: String, Codable, CaseIterable {
        case auto, wide, classic, square, vertical

        var label: String {
            switch self {
            case .auto: "Auto"
            case .wide: "16:9"
            case .classic: "4:3"
            case .square: "1:1"
            case .vertical: "9:16"
            }
        }

        /// Width over height, or nil to follow the recording.
        var ratio: Double? {
            switch self {
            case .auto: nil
            case .wide: 16.0 / 9
            case .classic: 4.0 / 3
            case .square: 1
            case .vertical: 9.0 / 16
            }
        }
    }

    /// Off shows the screen alone, edge to edge.
    var visible = true
    var fill = BackgroundStyle.Fill.gradient(0)
    /// Padding as a share of the recording's longer side.
    var padding = 0.06
    /// Corner radius as a share of the recording's shorter side.
    var cornerRadius = 0.02
    var shadow = true
    var aspect = Aspect.auto
}

struct StudioExportSettings: Codable, Equatable {
    enum Format: String, Codable, CaseIterable {
        case mp4, gif

        var label: String { rawValue.uppercased() }
        var fileExtension: String { rawValue }
    }

    enum Codec: String, Codable, CaseIterable {
        case h264, hevc

        var label: String { self == .h264 ? "H.264" : "HEVC" }
    }

    enum Resolution: String, Codable, CaseIterable {
        case original, uhd, fullHD, hd

        var label: String {
            switch self {
            case .original: "Original"
            case .uhd: "4K"
            case .fullHD: "1080p"
            case .hd: "720p"
            }
        }

        /// The box the video has to fit in, as long side by short side.
        var box: (Double, Double) {
            switch self {
            case .original, .uhd: (3840, 2160)
            case .fullHD: (1920, 1080)
            case .hd: (1280, 720)
            }
        }
    }

    enum Quality: String, Codable, CaseIterable {
        case high, medium, low

        var label: String { rawValue.capitalized }

        /// H.264 bits per pixel per frame. Screen content compresses well, so these are modest.
        var bitsPerPixel: Double {
            switch self {
            case .high: 0.1
            case .medium: 0.06
            case .low: 0.035
            }
        }
    }

    var format = Format.mp4
    var codec = Codec.h264
    var resolution = Resolution.original
    var fps = 60
    var quality = Quality.high
}

/// Where Studio projects live, and the files inside one.
///
/// A project is a folder, `<uuid>.cszstudio`, holding `screen.mp4` (raw screen and audio), `camera.mov` when
/// the camera was on, `events.json`, the cursor images in `cursors/`, `project.json` and `thumbnail.png`.
enum StudioLibrary {
    nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cleanshot Z", isDirectory: true)
            .appendingPathComponent("Studio", isDirectory: true)
    }

    static let pathExtension = "cszstudio"

    static func newProject(in folder: URL = defaultFolder) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(pathExtension)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func screen(_ project: URL) -> URL { project.appendingPathComponent("screen.mp4") }
    static func camera(_ project: URL) -> URL { project.appendingPathComponent("camera.mov") }
    static func events(_ project: URL) -> URL { project.appendingPathComponent("events.json") }
    static func cursors(_ project: URL) -> URL { project.appendingPathComponent("cursors", isDirectory: true) }
    static func document(_ project: URL) -> URL { project.appendingPathComponent("project.json") }
    static func thumbnail(_ project: URL) -> URL { project.appendingPathComponent("thumbnail.png") }

    /// When the project was last edited, from `project.json`, else when its folder last changed.
    nonisolated static func lastEdited(_ project: URL) -> Date? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        return (try? document(project).resourceValues(forKeys: keys))?.contentModificationDate
            ?? (try? project.resourceValues(forKeys: keys))?.contentModificationDate
    }

    /// Bytes used by everything inside `folder`.
    nonisolated static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Writes the picture History shows for the project.
    static func saveThumbnail(_ thumbnail: NSImage?, in project: URL) {
        guard let image = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: Self.thumbnail(project))
    }

    static func save(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }

    /// Loads `project.json`. Settings missing from an older file take their defaults, so a project saved by an
    /// earlier version keeps opening as the edit model grows.
    static func loadProject(_ project: URL) throws -> StudioProject {
        try decodeProject(Data(contentsOf: document(project)))
    }

    static func decodeProject(_ data: Data) throws -> StudioProject {
        var project = try decode(data, filling: StudioProject(name: "", created: .now))
        project.version = max(project.version, StudioProject.currentVersion)
        return project
    }

    /// Decodes `data`, taking each value it lacks from `defaults`.
    static func decode<T: Codable>(_ data: Data, filling defaults: T) throws -> T {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let base = try JSONSerialization.jsonObject(with: encoder.encode(defaults))
        let saved = try JSONSerialization.jsonObject(with: data)
        let merged = try JSONSerialization.data(withJSONObject: merge(base, saved))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: merged)
    }

    /// `saved` with the keys it lacks filled in from `defaults`, at every level.
    private static func merge(_ defaults: Any, _ saved: Any) -> Any {
        guard let defaults = defaults as? [String: Any], var saved = saved as? [String: Any] else { return saved }
        for (key, value) in defaults {
            saved[key] = saved[key].map { merge(value, $0) } ?? value
        }
        return saved
    }
}

/// Everything a Studio recording runs besides the screen itself: the event log and the camera file.
/// It owns the project folder until the recording is saved or thrown away.
@MainActor
final class StudioSession {
    let project: URL
    let name: String
    private let events: StudioEventRecorder
    private weak var camera: CameraBubble?
    private var cameraRecording = false
    /// Each restart records the camera to a new file, so a file being finished can't clash with the next one.
    private var cameraTake = 1
    /// When the camera file started, on the host clock.
    private var cameraStart: Double?

    private var cameraTakeURL: URL { project.appendingPathComponent("camera \(cameraTake).mov") }

    init(project: URL, name: String, target: StudioEventRecorder.Target, size: CGSize, scale: CGFloat) {
        self.project = project
        self.name = name
        events = StudioEventRecorder(target: target, size: size, scale: scale, cursorFolder: StudioLibrary.cursors(project))
    }

    func start(camera: CameraBubble?) {
        self.camera = camera
        events.start()
    }

    /// Keeps the camera in step with the screen: it starts with the first frame and pauses with the recording.
    func recordingChanged(to phase: Recording.Phase?) {
        guard let camera else { return }
        switch phase {
        case .recording:
            if !cameraRecording {
                cameraRecording = camera.startRecording(to: cameraTakeURL)
            } else {
                camera.resumeRecording()
            }
        case .paused, .starting:
            if cameraRecording { camera.pauseRecording() }
        case .stopping, nil:
            break
        }
    }

    /// Throws away the events and camera footage so far, for a restarted recording.
    func restart() {
        events.reset()
        guard cameraRecording, let camera else { return }
        cameraRecording = false
        let url = cameraTakeURL
        cameraTake += 1
        Task {
            _ = await camera.stopRecording()
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Ends the event log and the camera file. Call before closing the camera.
    func stopInputs() async {
        events.stop()
        guard cameraRecording, let camera else { return }
        cameraStart = camera.recordingStart
        if let file = await camera.stopRecording() {
            try? FileManager.default.moveItem(at: file, to: StudioLibrary.camera(project))
        }
    }

    /// Writes the event log, project and thumbnail next to the saved screen file.
    func save(clock: StudioClock, thumbnail: NSImage?) throws {
        var log = events.log.mapped(by: clock)
        if let start = cameraStart, let first = clock.segments.first?.hostStart, first.isFinite,
           FileManager.default.fileExists(atPath: StudioLibrary.camera(project).path) {
            log.cameraOffset = start - first
        }
        try StudioLibrary.save(log, to: StudioLibrary.events(project))
        var document = StudioDefaults.load().project(name: name, created: .now)
        document.addAutoZooms(events: log, duration: clock.duration)
        try StudioLibrary.save(document, to: StudioLibrary.document(project))
        StudioLibrary.saveThumbnail(thumbnail, in: project)
    }

    /// Removes the project folder, for a deleted or failed recording.
    func discard() {
        events.stop()
        try? FileManager.default.removeItem(at: project)
    }
}

/// Saved as one string, like "gradient 2", so a project file stays readable and merges cleanly with defaults.
extension BackgroundStyle.Fill: Codable {
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        let parts = text.split(separator: " ")
        let index = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        switch parts.first {
        case "solid": self = .solid(index)
        case "wallpaper": self = .wallpaper
        default: self = .gradient(index)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .gradient(index): try container.encode("gradient \(index)")
        case let .solid(index): try container.encode("solid \(index)")
        case .wallpaper: try container.encode("wallpaper")
        }
    }
}

extension StudioCameraStyle {
    /// The shape and size the camera bubble had while recording, so the video starts out looking the same.
    static func matchingBubble(_ defaults: UserDefaults = .standard) -> StudioCameraStyle {
        var style = StudioCameraStyle()
        if defaults.string(forKey: "cameraShape") == CameraBubble.Shape.square.rawValue { style.shape = .roundedSquare }
        switch defaults.string(forKey: "cameraSize") {
        case CameraBubble.Size.small.rawValue: style.size = .small
        case CameraBubble.Size.large.rawValue: style.size = .large
        default: style.size = .medium
        }
        return style
    }
}
