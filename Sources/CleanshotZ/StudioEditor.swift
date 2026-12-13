import AppKit
import AVFoundation
import SwiftUI

/// The open Studio project: its edits, the live preview, undo, autosave and export.
@MainActor
final class StudioEditorModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case background = "Background", cursor = "Cursor", zoom = "Zoom", camera = "Camera", keystrokes = "Keystrokes"

        var symbol: String {
            switch self {
            case .background: "photo"
            case .cursor: "cursorarrow"
            case .zoom: "plus.magnifyingglass"
            case .camera: "video"
            case .keystrokes: "command"
            }
        }
    }

    let projectURL: URL
    let player = AVPlayer()
    @Published private(set) var project: StudioProject
    @Published private(set) var assets: StudioAssets?
    @Published private(set) var loadError: String?
    /// Where playback is, in seconds of the raw recording.
    @Published private(set) var playhead = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var frames: [NSImage] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// 0 to 1 while exporting, else nil.
    @Published private(set) var exportProgress: Double?
    @Published var tab = Tab.background
    /// The zoom picked on the zoom track.
    @Published var selectedZoom: StudioZoom.ID?
    /// The clip picked on the filmstrip, by index.
    @Published var selectedClip: Int?
    @Published var showsExport = false

    private var undoStack: [StudioProject] = [] { didSet { canUndo = !undoStack.isEmpty } }
    private var redoStack: [StudioProject] = [] { didSet { canRedo = !redoStack.isEmpty } }
    /// The setting changed last and when, so a slider drag undoes as one step.
    private var lastEdit: (key: AnyKeyPath, time: Date)?
    private var dirty = false
    private var tracks = StudioTracks.empty
    private var compositionDuration = CMTime.zero
    private var observer: Any?
    private var saveTask: Task<Void, Never>?
    private var rebuildTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?

    /// The preview renders at most this size, long side by short side. Export uses its own resolution.
    static let previewBox = (1920.0, 1080.0)
    /// Shortest clip the handles and Split allow, in seconds.
    static let minimumClipLength = 0.3

    init(project url: URL) {
        projectURL = url
        project = (try? StudioLibrary.loadProject(url))
            ?? StudioDefaults.load().project(name: url.deletingPathExtension().lastPathComponent, created: .now)
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        Task { await load() }
    }

    var sourceDuration: Double { assets?.duration ?? 0 }
    var timeline: StudioTimeline { StudioTimeline(clips: project.clips, sourceDuration: sourceDuration) }
    var trimStart: Double { timeline.clips.first?.start ?? 0 }
    /// True once anything was cut or split.
    var hasCuts: Bool { timeline.clips.count > 1 || timeline.duration < sourceDuration - 0.01 }
    var isExporting: Bool { exportProgress != nil }
    var hasCursorData: Bool { !(assets?.events.cursor.isEmpty ?? true) }
    var hasCamera: Bool { assets?.camera != nil }
    var keyCount: Int { assets?.events.keys.count ?? 0 }
    /// Where the playhead is in the edited video.
    var outputTime: Double { timeline.outputTime(source: playhead) ?? 0 }
    var exportSize: CGSize? { assets.map { StudioExporter.renderSize(project, video: $0.videoSize) } }

    private func load() async {
        do {
            let assets = try await StudioAssets.load(projectURL)
            self.assets = assets
            if !project.autoZoomed {
                // Projects from before Smart Zooms get theirs the first time they open.
                var next = project
                next.addAutoZooms(events: assets.events, duration: assets.duration)
                project = next
                dirty = true
                scheduleSave()
            }
            rebuild()
            await loadFrames(assets)
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: Editing

    /// Changes one setting. Repeated changes to the same setting within a second undo as one step.
    func edit<Value: Equatable>(_ keyPath: WritableKeyPath<StudioProject, Value>, _ value: Value, undoable: Bool = true) {
        guard project[keyPath: keyPath] != value else { return }
        let now = Date()
        if undoable {
            if lastEdit?.key != keyPath || now.timeIntervalSince(lastEdit?.time ?? .distantPast) > 1 {
                undoStack.append(project)
                redoStack = []
            }
            lastEdit = (keyPath, now)
        }
        var next = project
        next[keyPath: keyPath] = value
        apply(next)
    }

    func binding<Value: Equatable>(_ keyPath: WritableKeyPath<StudioProject, Value>, undoable: Bool = true) -> Binding<Value> {
        Binding(get: { self.project[keyPath: keyPath] }, set: { self.edit(keyPath, $0, undoable: undoable) })
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        lastEdit = nil
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        lastEdit = nil
        apply(next)
    }

    private func apply(_ next: StudioProject) {
        let old = project
        project = next
        dirty = true
        if old.clips != next.clips {
            scheduleRebuild()
        } else if Self.drawsDifferently(old, next) {
            redraw()
        }
        if let id = selectedZoom, !next.zooms.contains(where: { $0.id == id }) { selectedZoom = nil }
        if let index = selectedClip, index >= timeline.clips.count { selectedClip = nil }
        scheduleSave()
    }

    /// True when the preview changes. Export settings and the name don't show in it.
    static func drawsDifferently(_ old: StudioProject, _ new: StudioProject) -> Bool {
        var old = old
        old.export = new.export
        old.name = new.name
        return old != new
    }

    // MARK: Zooms

    var selectedZoomValue: StudioZoom? { project.zooms.first { $0.id == selectedZoom } }

    /// Replaces the zoom with the same id.
    func updateZoom(_ zoom: StudioZoom) {
        guard let index = project.zooms.firstIndex(where: { $0.id == zoom.id }) else { return }
        var zooms = project.zooms
        var changed = zoom
        changed.auto = false
        zooms[index] = changed
        edit(\.zooms, zooms)
    }

    func zoomBinding<Value: Equatable>(_ keyPath: WritableKeyPath<StudioZoom, Value>, fallback: Value) -> Binding<Value> {
        Binding(get: { self.selectedZoomValue?[keyPath: keyPath] ?? fallback }, set: { value in
            guard var zoom = self.selectedZoomValue else { return }
            zoom[keyPath: keyPath] = value
            self.updateZoom(zoom)
        })
    }

    /// Adds a zoom starting at `source`, or at the playhead.
    func addZoom(at source: Double? = nil) {
        let length = min(StudioZoom.addedLength, sourceDuration)
        guard length >= StudioZoom.minimumLength * 0.5 else { return }
        let start = min(max(0, source ?? playhead), sourceDuration - length)
        let zoom = StudioZoom(start: start, end: start + length)
        edit(\.zooms, (project.zooms + [zoom]).sorted { $0.start < $1.start })
        selectedZoom = zoom.id
        tab = .zoom
    }

    func deleteZoom(_ id: StudioZoom.ID) {
        edit(\.zooms, project.zooms.filter { $0.id != id })
    }

    /// Replaces the automatic zooms with new ones from the clicks and typing. Zooms added or changed by hand stay.
    func regenerateZooms() {
        guard let assets else { return }
        let manual = project.zooms.filter { !$0.auto }
        let fresh = StudioZoom.auto(from: assets.events, duration: assets.duration, scale: project.autoZoomScale)
        edit(\.zooms, (manual + fresh).sorted { $0.start < $1.start })
    }

    var autoZoomCount: Int { project.zooms.filter(\.auto).count }

    /// Removes what's selected on the timeline.
    func deleteSelection() {
        if let id = selectedZoom {
            deleteZoom(id)
        } else if let index = selectedClip {
            deleteClip(index)
        }
    }

    // MARK: Trim

    /// Moves the start of a clip, between the end of the clip before it and its own end.
    func setClipStart(_ index: Int, _ value: Double) {
        guard let clips = timeline.settingStart(index, to: value, minimum: Self.minimumClipLength) else { return }
        playhead = clips[index].start
        selectedClip = index
        edit(\.clips, clips)
    }

    /// Moves the end of a clip, between its own start and the start of the clip after it.
    func setClipEnd(_ index: Int, _ value: Double) {
        guard let clips = timeline.settingEnd(index, to: value, minimum: Self.minimumClipLength, sourceDuration: sourceDuration) else { return }
        playhead = clips[index].end
        selectedClip = index
        edit(\.clips, clips)
    }

    /// The clip at a time of the raw recording.
    func clipIndex(at source: Double) -> Int? {
        timeline.clips.firstIndex { source >= $0.start && source <= $0.end }
    }

    /// Splits the clip under the playhead in two.
    func split() {
        guard let index = clipIndex(at: playhead),
              let clips = timeline.splitting(at: playhead, minimum: Self.minimumClipLength) else { return }
        edit(\.clips, clips)
        selectedClip = index + 1
        selectedZoom = nil
    }

    var canSplit: Bool { timeline.splitting(at: playhead, minimum: Self.minimumClipLength) != nil }

    /// Cuts a clip out of the video. The last clip can't go.
    func deleteClip(_ index: Int) {
        guard let clips = timeline.deleting(index) else { return }
        selectedClip = nil
        edit(\.clips, clips)
        seek(to: playhead)
    }

    /// Keeps the whole recording again.
    func resetClips() {
        selectedClip = nil
        edit(\.clips, [])
    }

    // MARK: Playback

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        isPlaying = player.timeControlStatus != .paused
        // While paused the playhead is set directly, and the player may still hold the previous composition.
        if isPlaying { playhead = timeline.sourceTime(output: seconds) }
    }

    func togglePlayback() {
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        if outputTime >= timeline.duration - 0.05 { seek(to: trimStart) }
        player.play()
        isPlaying = true
    }

    /// Moves to a time in the raw recording, or to the nearest part that's kept.
    func seek(to source: Double) {
        let kept = timeline.nearestKept(source: min(max(source, 0), sourceDuration))
        playhead = kept
        player.seek(to: StudioComposition.time(timeline.outputTime(source: kept) ?? 0), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// A new composition for changed clips. Waits a moment so a handle drag doesn't rebuild on every step.
    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task {
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            rebuild()
        }
    }

    private func rebuild() {
        guard let assets else { return }
        let resume = isPlaying
        do {
            let (composition, tracks) = try StudioComposition.make(assets, timeline: timeline)
            self.tracks = tracks
            compositionDuration = composition.duration
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = videoComposition(assets)
            player.replaceCurrentItem(with: item)
            seek(to: playhead)
            if resume { player.play() }
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Shows changed settings without rebuilding the composition.
    private func redraw() {
        guard let assets, let item = player.currentItem else { return }
        item.videoComposition = videoComposition(assets)
        if !isPlaying { seek(to: playhead) }
    }

    private func videoComposition(_ assets: StudioAssets) -> AVVideoComposition {
        let state = StudioRenderState(project: project, assets: assets, box: Self.previewBox)
        return StudioComposition.videoComposition(tracks, duration: compositionDuration, state: state, fps: assets.frameRate)
    }

    private func loadFrames(_ assets: StudioAssets) async {
        let generator = AVAssetImageGenerator(asset: assets.asset)
        generator.maximumSize = CGSize(width: 240, height: 240)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let count = 14
        var images: [NSImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: assets.duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image else { continue }
            images.append(NSImage(cgImage: frame, size: .zero))
        }
        frames = images
    }

    // MARK: Saving and export

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    /// Writes `project.json` if anything changed since the last save.
    func save() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        do {
            try StudioLibrary.save(project, to: StudioLibrary.document(projectURL))
            dirty = false
        } catch {
            loadError = "Couldn’t save the project. \(error.localizedDescription)"
        }
    }

    func startExport(to destination: URL, done: @escaping (Result<URL, Error>) -> Void) {
        guard let assets, exportTask == nil else { return }
        player.pause()
        isPlaying = false
        save()
        exportProgress = 0
        let project = project
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                if self?.exportProgress != nil { self?.exportProgress = value }
            }
        }
        exportTask = Task {
            let result: Result<URL, Error>
            do {
                try await StudioExporter.export(project, assets: assets, to: destination, progress: report)
                result = .success(destination)
            } catch {
                result = .failure(error)
            }
            exportProgress = nil
            exportTask = nil
            done(result)
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func tearDown() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        rebuildTask?.cancel()
        exportTask?.cancel()
        save()
    }
}

/// The Studio editor: a live preview of the edited video, an inspector for the background and cursor, and
/// trim handles. Edits save on their own. Export renders an MP4 or a GIF into the capture folder.
@MainActor
final class StudioEditorWindow: NSObject, NSWindowDelegate {
    let project: URL
    let model: StudioEditorModel
    private let window: NSWindow
    /// Where to export, given the file extension.
    private let destination: (String) -> URL
    var onClose: (() -> Void)?
    var onExport: ((URL) -> Void)?

    init(project: URL, destination: @escaping (String) -> URL) {
        self.project = project
        self.destination = destination
        model = StudioEditorModel(project: project)
        let visible = NSScreen.atPointer?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: min(1180, visible.width * 0.92), height: min(760, visible.height * 0.92))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = model.project.name
        window.subtitle = "Studio"
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 900, height: 560)
        window.delegate = self
        window.contentView = NSHostingView(rootView: StudioEditorView(model: model))

        let bar = NSHostingView(rootView: StudioToolbar(model: model, export: { [weak self] in self?.export() }))
        bar.frame.size = CGSize(width: StudioToolbar.width, height: 38)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
        window.center()
        window.setFrameAutosaveName("Studio Editor")
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func export() {
        model.showsExport = false
        model.startExport(to: destination(model.project.export.format.fileExtension)) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(url):
                onExport?(url)
            case .failure(is CancellationError):
                break
            case let .failure(error):
                let alert = NSAlert()
                alert.messageText = "Couldn’t export the recording"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window) { _ in }
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !model.isExporting }

    func windowWillClose(_ notification: Notification) {
        model.tearDown()
        onClose?()
        onClose = nil
    }
}
