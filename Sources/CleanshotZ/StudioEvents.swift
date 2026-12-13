import AppKit

/// Maps host clock times to times in a joined Studio recording. Each segment starts at the host time of
/// its first frame and lasts as long as its file, so time spent paused falls between segments.
struct StudioClock: Codable, Equatable {
    struct Segment: Codable, Equatable {
        /// Host clock time of the segment's first frame, or NaN when it wasn't seen.
        var hostStart: Double
        /// Length of the segment's file in seconds.
        var duration: Double
    }

    var segments: [Segment]

    var duration: Double { segments.reduce(0) { $0 + $1.duration } }

    /// Time in the joined video, or nil when `host` falls in a pause, before the first frame or after the end.
    func videoTime(host: Double) -> Double? {
        var offset = 0.0
        for segment in segments {
            if segment.hostStart.isFinite, host >= segment.hostStart, host <= segment.hostStart + segment.duration {
                return offset + host - segment.hostStart
            }
            offset += segment.duration
        }
        return nil
    }
}

/// What happened on screen during a Studio recording besides the picture: where the cursor was and what it
/// looked like, clicks, shortcut keys and typing. Saved as `events.json` in the project.
///
/// Positions are in points from the top-left corner of the recorded area or window. Times are in seconds.
/// While recording they are host clock times, and `mapped(by:)` turns them into times in the joined video.
struct StudioEventLog: Codable, Equatable {
    static let currentVersion = 1

    struct CursorSample: Codable, Equatable {
        var t: Double
        var x: Double
        var y: Double
    }

    /// The cursor took on the look stored under `id` in `cursorImages`.
    struct ShapeChange: Codable, Equatable {
        var t: Double
        var id: String
    }

    /// A cursor image saved as `cursors/<id>.png`. Sizes are in points.
    struct CursorImage: Codable, Equatable {
        var width: Double
        var height: Double
        var hotspotX: Double
        var hotspotY: Double
    }

    struct Click: Codable, Equatable {
        enum Button: String, Codable { case left, right }
        var t: Double
        var x: Double
        var y: Double
        var button: Button
        /// True for the press, false for the release.
        var down: Bool
    }

    /// A shortcut or named key, such as ⌘C or ↩.
    struct Key: Codable, Equatable {
        var t: Double
        var label: String
    }

    /// Where a recorded window was, in global points from the top-left of the main display.
    struct WindowFrame: Codable, Equatable {
        var t: Double
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    /// Written to events.json so later versions can read older logs. Nothing reads it yet.
    var version = currentVersion // swiftlint:disable:this unused_declaration
    /// The recorded area or window, in points.
    var width: Double
    var height: Double
    /// Pixels per point of the recording.
    var scale: Double
    var cursor: [CursorSample] = []
    var cursorShapes: [ShapeChange] = []
    var cursorImages: [String: CursorImage] = [:]
    var clicks: [Click] = []
    var keys: [Key] = []
    /// Times of plain key presses. Which key it was is never stored.
    var typing: [Double] = []
    var windowFrames: [WindowFrame] = []
    /// Time in the video when the camera file starts. Negative when the camera started first.
    var cameraOffset: Double?

    /// The log with every time moved onto the video's timeline. Events in pauses or outside the video are
    /// dropped. A cursor shape that started earlier carries over to the start of the next segment.
    func mapped(by clock: StudioClock) -> Self {
        var log = self
        log.cursor = cursor.compactMap { sample in clock.videoTime(host: sample.t).map { .init(t: $0, x: sample.x, y: sample.y) } }
        log.clicks = clicks.compactMap { click in
            clock.videoTime(host: click.t).map { .init(t: $0, x: click.x, y: click.y, button: click.button, down: click.down) }
        }
        log.keys = keys.compactMap { key in clock.videoTime(host: key.t).map { .init(t: $0, label: key.label) } }
        log.typing = typing.compactMap { clock.videoTime(host: $0) }
        log.windowFrames = windowFrames.compactMap { frame in
            clock.videoTime(host: frame.t).map { .init(t: $0, x: frame.x, y: frame.y, width: frame.width, height: frame.height) }
        }
        log.cursorShapes = Self.mapShapes(cursorShapes, by: clock)
        log.cursorImages = cursorImages.filter { id, _ in log.cursorShapes.contains { $0.id == id } }
        return log
    }

    /// A shape set during a pause still applies when recording resumes, so each segment starts with the
    /// shape that was current at its first frame.
    private static func mapShapes(_ changes: [ShapeChange], by clock: StudioClock) -> [ShapeChange] {
        var result: [ShapeChange] = []
        var offset = 0.0
        for segment in clock.segments {
            defer { offset += segment.duration }
            guard segment.hostStart.isFinite else { continue }
            let end = segment.hostStart + segment.duration
            if let current = changes.last(where: { $0.t <= segment.hostStart }) {
                result.append(.init(t: offset, id: current.id))
            }
            for change in changes where change.t > segment.hostStart && change.t <= end {
                result.append(.init(t: offset + change.t - segment.hostStart, id: change.id))
            }
        }
        // Drops repeats, like a segment starting with the shape the last one ended with.
        return result.reduce(into: []) { kept, change in
            if kept.last?.id != change.id { kept.append(change) }
        }
    }
}

/// Logs the cursor, clicks and keys while a Studio recording runs. Everything is stamped with the host
/// clock, the same clock as the recorded frames, so it can be lined up with the video afterwards.
@MainActor
final class StudioEventRecorder {
    enum Target {
        /// An area in global points from the top-left of the main display.
        case area(CGRect)
        case window(CGWindowID)
    }

    private(set) var log: StudioEventLog
    private let target: Target
    private let cursorFolder: URL
    private var timer: Timer?
    private var monitors: [Any] = []
    private var tick = 0
    private var origin: CGPoint
    private var lastCursorID: String?

    /// Cursor position samples per second.
    static let sampleRate = 120.0

    init(target: Target, size: CGSize, scale: CGFloat, cursorFolder: URL) {
        self.target = target
        self.cursorFolder = cursorFolder
        log = StudioEventLog(width: size.width, height: size.height, scale: scale)
        if case let .area(area) = target { origin = area.origin } else { origin = .zero }
    }

    /// Converts an area in AppKit screen coordinates to global points from the top-left of the main display.
    static func globalTopLeft(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    func start() {
        try? FileManager.default.createDirectory(at: cursorFolder, withIntermediateDirectories: true)
        sample()
        let timer = Timer(timeInterval: 1 / Self.sampleRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        let onMouse: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.click(event) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: onMouse) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouse, handler: { onMouse($0); return $0 }) {
            monitors.append(local)
        }
        // Key presses from other apps need Accessibility. Without it Studio records no keys or typing.
        let onKey: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.key(event) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: onKey) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { onKey($0); return $0 }) {
            monitors.append(local)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// Forgets everything logged so far, for a restarted recording. Saved cursor images stay, since they're reused.
    func reset() {
        let images = log.cursorImages
        log = StudioEventLog(width: log.width, height: log.height, scale: log.scale)
        log.cursorImages = images
        lastCursorID = nil
        sample()
    }

    private func sample() {
        let now = CACurrentMediaTime()
        if case let .window(id) = target, tick.isMultiple(of: 4), let frame = Self.frame(of: id) {
            origin = frame.origin
            log.windowFrames.append(.init(t: now, x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
        }
        if let location = CGEvent(source: nil)?.location {
            log.cursor.append(.init(t: now, x: location.x - origin.x, y: location.y - origin.y))
        }
        if tick.isMultiple(of: 8) { sampleShape(at: now) }
        tick += 1
    }

    private func sampleShape(at time: Double) {
        let cursor = NSCursor.currentSystem ?? .arrow
        guard let id = store(cursor), id != lastCursorID else { return }
        lastCursorID = id
        log.cursorShapes.append(.init(t: time, id: id))
    }

    /// Saves the cursor's image once and returns its id, a hash of the pixels and hotspot.
    private func store(_ cursor: NSCursor) -> String? {
        guard let image = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let pixels = image.dataProvider?.data as Data? else { return nil }
        var hasher = Hasher()
        hasher.combine(pixels)
        hasher.combine(image.width)
        hasher.combine(cursor.hotSpot.x)
        hasher.combine(cursor.hotSpot.y)
        let id = String(UInt(bitPattern: hasher.finalize()), radix: 16)
        guard log.cursorImages[id] == nil else { return id }
        let url = cursorFolder.appendingPathComponent("\(id).png")
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: url)) != nil else { return nil }
        log.cursorImages[id] = .init(width: cursor.image.size.width, height: cursor.image.size.height,
                                     hotspotX: cursor.hotSpot.x, hotspotY: cursor.hotSpot.y)
        return id
    }

    private func click(_ event: NSEvent) {
        guard let location = event.cgEvent?.location else { return }
        let down = event.type == .leftMouseDown || event.type == .rightMouseDown
        let button: StudioEventLog.Click.Button = event.type == .leftMouseDown || event.type == .leftMouseUp ? .left : .right
        log.clicks.append(.init(t: event.timestamp, x: location.x - origin.x, y: location.y - origin.y,
                                button: button, down: down))
    }

    private func key(_ event: NSEvent) {
        guard let stroke = Keystroke(keyCode: Int(event.keyCode), characters: event.characters,
                                     baseCharacters: event.characters(byApplyingModifiers: []),
                                     modifiers: event.modifierFlags, mode: .all) else { return }
        if stroke.isTyping {
            log.typing.append(event.timestamp)
        } else {
            log.keys.append(.init(t: event.timestamp, label: stroke.label))
        }
    }

    /// A window's frame in global points from the top-left of the main display.
    private static func frame(of id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }
}
