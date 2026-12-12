import AppKit
import AVKit

/// The edits of a Studio recording, saved as `project.json`. Later phases add the edit model.
struct StudioProject: Codable, Equatable {
    static let currentVersion = 1

    var version = currentVersion
    var name: String
    var created: Date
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

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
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
        try StudioLibrary.save(StudioProject(name: name, created: .now), to: StudioLibrary.document(project))
        if let image = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? png.write(to: StudioLibrary.thumbnail(project))
        }
    }

    /// Removes the project folder, for a deleted or failed recording.
    func discard() {
        events.stop()
        try? FileManager.default.removeItem(at: project)
    }
}

/// The Studio window. For now it plays the raw screen recording. The editor arrives in the next phase.
@MainActor
final class StudioWindow: NSObject, NSWindowDelegate {
    let project: URL
    private let window: NSWindow
    private let player: AVPlayer
    var onClose: (() -> Void)?

    init(project: URL) {
        self.project = project
        player = AVPlayer(url: StudioLibrary.screen(project))
        let name = (try? StudioLibrary.load(StudioProject.self, from: StudioLibrary.document(project)))?.name ?? "Studio"
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = name
        window.subtitle = "Studio"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 480, height: 320)
        window.delegate = self
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        window.contentView = view
        window.setFrameAutosaveName("Studio")
    }

    func show() {
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        onClose?()
    }
}
