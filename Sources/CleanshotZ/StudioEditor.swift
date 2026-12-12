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
    private var tracks = StudioTracks.none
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
    var trimEnd: Double { timeline.clips.last?.end ?? sourceDuration }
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

// MARK: - Views

private struct StudioEditorView: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                preview
                Divider()
                StudioInspector(model: model)
                    .frame(width: 280)
            }
            Divider()
            StudioTransport(model: model)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .disabled(model.isExporting || model.assets == nil)
        }
        .frame(minWidth: 900, minHeight: 560)
        .background {
            Button("Delete", action: model.deleteSelection)
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(model.isExporting)
                .opacity(0)
                .allowsHitTesting(false)
        }
    }

    private var preview: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let error = model.loadError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            } else {
                PlayerSurface(player: model.player)
                    .padding(.top, 52)
                    .padding([.horizontal, .bottom], 20)
                if model.assets == nil { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { if model.assets != nil, !model.isExporting { model.togglePlayback() } }
    }
}

/// Undo, redo, the canvas shape and Export, at the trailing end of the title bar.
private struct StudioToolbar: View {
    @ObservedObject var model: StudioEditorModel
    let export: () -> Void

    static let width: CGFloat = 400

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo || model.isExporting)
                .help("Undo (⌘Z)")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo || model.isExporting)
                .help("Redo (⇧⌘Z)")
            Picker("Aspect ratio", selection: model.binding(\.background.aspect)) {
                ForEach(StudioBackground.Aspect.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(!model.project.background.visible || model.isExporting)
            .help("Shape of the video. Needs the background.")
            if let progress = model.exportProgress {
                ProgressView(value: progress)
                    .frame(width: 100)
                Button("Cancel", action: model.cancelExport)
            } else {
                Button("Export") { model.showsExport.toggle() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.assets == nil)
                    .help("Export an MP4 or a GIF to the capture folder (⌘E)")
                    .popover(isPresented: $model.showsExport, arrowEdge: .bottom) {
                        StudioExportPanel(model: model, export: export)
                    }
            }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.width, height: 38)
    }
}

private struct StudioExportPanel: View {
    @ObservedObject var model: StudioEditorModel
    let export: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Format").foregroundStyle(.secondary)
                    Picker("Format", selection: model.binding(\.export.format, undoable: false)) {
                        ForEach(StudioExportSettings.Format.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if model.project.export.format == .mp4 {
                    GridRow {
                        Text("Codec").foregroundStyle(.secondary)
                        Picker("Codec", selection: model.binding(\.export.codec, undoable: false)) {
                            ForEach(StudioExportSettings.Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Resolution").foregroundStyle(.secondary)
                        Picker("Resolution", selection: model.binding(\.export.resolution, undoable: false)) {
                            ForEach(StudioExportSettings.Resolution.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Frame rate").foregroundStyle(.secondary)
                        Picker("Frame rate", selection: model.binding(\.export.fps, undoable: false)) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Quality").foregroundStyle(.secondary)
                        Picker("Quality", selection: model.binding(\.export.quality, undoable: false)) {
                            ForEach(StudioExportSettings.Quality.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
            }
            if let size = model.exportSize {
                let kind = model.project.export.format == .gif
                    ? "GIF · \(Int(GIFEncoder.defaultFrameRate)) fps" : model.project.export.codec.label
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height)) · \(kind) · \(StudioTransport.clock(model.timeline.duration))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if model.project.export.format == .gif {
                Text("A looping GIF without sound. Short clips make smaller files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Export", action: export)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

private struct StudioInspector: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.tab) {
                ForEach(StudioEditorModel.Tab.allCases, id: \.self) { tab in
                    Image(systemName: tab.symbol).help(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 52)
            .padding(.bottom, 4)
            Text(model.tab.rawValue)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.tab {
                    case .background: background
                    case .cursor: cursor
                    case .zoom: zoom
                    case .camera: camera
                    case .keystrokes: keystrokes
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.isExporting)
    }

    @ViewBuilder
    private var background: some View {
        Toggle("Background", isOn: model.binding(\.background.visible))
            .toggleStyle(.switch)
        Group {
            section("Backdrop") {
                BackgroundFillGrid(selected: model.project.background.fill) { model.edit(\.background.fill, $0) }
            }
            section("Padding") {
                Slider(value: model.binding(\.background.padding), in: 0.02...0.2)
            }
            section("Corner radius") {
                Slider(value: model.binding(\.background.cornerRadius), in: 0...0.08)
            }
            Toggle("Shadow", isOn: model.binding(\.background.shadow))
        }
        .disabled(!model.project.background.visible)
    }

    @ViewBuilder
    private var camera: some View {
        if model.assets != nil, !model.hasCamera {
            Text("This recording has no camera. Turn the camera on in the recording options to record one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Toggle("Show camera", isOn: model.binding(\.camera.visible))
                .toggleStyle(.switch)
            Group {
                section("Shape") {
                    Picker("Shape", selection: model.binding(\.camera.shape)) {
                        ForEach(StudioCameraStyle.Shape.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Size") {
                    Picker("Size", selection: model.binding(\.camera.size)) {
                        ForEach(StudioCameraStyle.Size.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Position") {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            cornerButton(.topLeft)
                            cornerButton(.topRight)
                        }
                        GridRow {
                            cornerButton(.bottomLeft)
                            cornerButton(.bottomRight)
                        }
                    }
                }
                Toggle("Mirror", isOn: model.binding(\.camera.mirrored))
                    .help("Flip the camera like a mirror, the way the bubble showed it while recording")
            }
            .disabled(!model.project.camera.visible)
        }
    }

    private func cornerButton(_ corner: StudioCameraStyle.Corner) -> some View {
        let selected = model.project.camera.corner == corner
        let top = corner == .topLeft || corner == .topRight
        let left = corner == .topLeft || corner == .bottomLeft
        return Button {
            model.edit(\.camera.corner, corner)
        } label: {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(selected ? 0.25 : 0.1))
                .overlay(alignment: Alignment(horizontal: left ? .leading : .trailing, vertical: top ? .top : .bottom)) {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary)
                        .frame(width: 12, height: 12)
                        .padding(6)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
                }
                .frame(width: 72, height: 44)
        }
        .buttonStyle(.plain)
        .help(corner.label)
    }

    @ViewBuilder
    private var keystrokes: some View {
        if model.assets != nil, model.keyCount == 0 {
            Text("No shortcuts were pressed in this recording. Studio logs shortcuts when Cleanshot Z has Accessibility access.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Toggle("Show shortcuts", isOn: model.binding(\.keystrokes.visible))
                .toggleStyle(.switch)
            Group {
                section("Position") {
                    Picker("Position", selection: model.binding(\.keystrokes.position)) {
                        ForEach(StudioKeystrokeStyle.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Size") {
                    Picker("Size", selection: model.binding(\.keystrokes.size)) {
                        ForEach(StudioKeystrokeStyle.Size.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Style") {
                    Picker("Style", selection: model.binding(\.keystrokes.dark)) {
                        Text("Dark").tag(true)
                        Text("Light").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Text(model.keyCount == 1 ? "1 shortcut in this recording." : "\(model.keyCount) shortcuts in this recording.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(!model.project.keystrokes.visible)
        }
    }

    @ViewBuilder
    private var zoom: some View {
        if let selected = model.selectedZoomValue {
            section("Zoom level") {
                HStack {
                    Slider(value: model.zoomBinding(\.scale, fallback: StudioZoom.defaultScale), in: StudioZoom.scales)
                    Text(verbatim: String(format: "%.2g×", selected.scale))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            section("Movement") {
                Picker("Movement", selection: model.zoomBinding(\.follows, fallback: true)) {
                    Text("Follow cursor").tag(true)
                    Text("Stay still").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Text(verbatim: "\(StudioTransport.clock(selected.start)) – \(StudioTransport.clock(selected.end))\(selected.auto ? " · Smart Zoom" : "")")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("Delete Zoom", role: .destructive) { model.deleteZoom(selected.id) }
        } else {
            Text("Select a zoom on the zoom track to change it. Double-click the track to add one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        section("Smart Zooms") {
            Text(model.autoZoomCount == 1 ? "1 zoom added from clicks and typing." : "\(model.autoZoomCount) zooms added from clicks and typing.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Button("Add Zoom") { model.addZoom() }
                    .help("Add a zoom at the playhead")
                Button("Regenerate") { model.regenerateZooms() }
                    .help("Replace the Smart Zooms with new ones. Zooms you added or changed stay.")
            }
        }
        Divider()
        section("Motion blur") {
            HStack {
                Slider(value: model.binding(\.motionBlur), in: 0...1)
                Text(model.project.motionBlur < 0.01 ? "Off" : "\(Int((model.project.motionBlur * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            Text("Blurs zoom moves and a fast cursor.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cursor: some View {
        Toggle("Show cursor", isOn: model.binding(\.cursor.visible))
            .toggleStyle(.switch)
        if model.assets != nil, !model.hasCursorData {
            Text("This recording has no cursor data, so no cursor is drawn.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Group {
            section("Size") {
                HStack {
                    Slider(value: model.binding(\.cursor.size), in: 0.5...4)
                    Text(verbatim: String(format: "%.1f×", model.project.cursor.size))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            section("Smoothing") {
                HStack {
                    Slider(value: model.binding(\.cursor.smoothing), in: 0...1)
                    Text(model.project.cursor.smoothing < 0.01 ? "Off" : "\(Int((model.project.cursor.smoothing * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            Toggle("Hide when idle", isOn: model.binding(\.cursor.hidesWhenIdle))
                .help("Fade the cursor out after it rests for 2 seconds")
            section("Click effect") {
                Picker("Click effect", selection: model.binding(\.cursor.clickStyle)) {
                    Text("None").tag(StudioCursorStyle.ClickStyle.none)
                    Text("Ring").tag(StudioCursorStyle.ClickStyle.ring)
                    Text("Filled").tag(StudioCursorStyle.ClickStyle.filled)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Group {
                section("Click color") {
                    HStack(spacing: 6) {
                        ForEach(AnnotationDocument.palette.indices, id: \.self) { index in
                            colorSwatch(StudioColor(AnnotationDocument.palette[index]))
                        }
                    }
                }
                section("Click size") {
                    Slider(value: model.binding(\.cursor.clickSize), in: 0.5...2)
                }
            }
            .disabled(model.project.cursor.clickStyle == .none)
        }
        .disabled(!model.project.cursor.visible)
    }

    private func colorSwatch(_ color: StudioColor) -> some View {
        let selected = model.project.cursor.clickColor == color
        return Button {
            model.edit(\.cursor.clickColor, color)
        } label: {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .frame(width: 18, height: 18)
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
                .overlay {
                    if selected { Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) }
                }
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
    }
}

/// Play button, the trim track and the time.
private struct StudioTransport: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: model.togglePlayback) {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .keyboardShortcut(.space, modifiers: [])
                .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
                VStack(spacing: 6) {
                    StudioTrimTrack(model: model)
                        .frame(height: 48)
                    StudioZoomTrack(model: model)
                        .frame(height: 24)
                }
            }
            HStack(spacing: 10) {
                Text(verbatim: "\(Self.clock(model.outputTime)) / \(Self.clock(model.timeline.duration))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    model.split()
                } label: {
                    Label("Split", systemImage: "scissors")
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(!model.canSplit)
                .help("Split the clip at the playhead (S or ⌘B)")
                Button {
                    if let index = model.selectedClip { model.deleteClip(index) }
                } label: {
                    Label("Delete Clip", systemImage: "trash")
                }
                .disabled(model.selectedClip == nil || model.timeline.clips.count < 2)
                .help("Cut the selected clip out of the video (Delete)")
                if model.hasCuts {
                    Button("Reset Cuts", action: model.resetClips)
                        .buttonStyle(.link)
                        .font(.callout)
                        .help("Keep the whole recording")
                }
                Spacer()
                Text("Click a clip to select it. Drag its yellow edges to trim it.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .controlSize(.small)
            .background {
                Button("Split", action: model.split)
                    .keyboardShortcut("s", modifiers: [])
                    .disabled(!model.canSplit)
                    .opacity(0)
                    .allowsHitTesting(false)
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

/// The raw recording as a filmstrip. Kept clips have a yellow frame with handles to trim each end, cut parts
/// are dimmed, and the playhead can be dragged anywhere.
private struct StudioTrimTrack: View {
    @ObservedObject var model: StudioEditorModel
    @State private var dragOrigin: Double?

    private let handle: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let duration = max(model.sourceDuration, 0.001)
            let width = proxy.size.width - handle * 2
            let x = { (seconds: Double) in handle + CGFloat(seconds / duration) * width }
            let seconds = { (location: CGFloat) in Double((location - handle) / width) * duration }
            let height = proxy.size.height
            let clips = model.timeline.clips
            ZStack(alignment: .topLeading) {
                filmstrip
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: handle)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { value in
                        let time = seconds(value.location.x)
                        if value.translation == .zero {
                            model.selectedClip = model.clipIndex(at: time)
                            if model.selectedClip != nil { model.selectedZoom = nil }
                        }
                        model.seek(to: time)
                    })
                ForEach(Self.gaps(in: clips, duration: duration), id: \.start) { gap in
                    Color.black.opacity(0.6)
                        .frame(width: max(0, x(gap.end) - x(gap.start)), height: height)
                        .offset(x: x(gap.start))
                        .allowsHitTesting(false)
                }
                ForEach(clips.indices, id: \.self) { index in
                    let clip = clips[index]
                    let selected = model.selectedClip == index
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.yellow, lineWidth: 3)
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color.white, lineWidth: 2)
                                    .padding(3)
                            }
                        }
                        .frame(width: max(0, x(clip.end) - x(clip.start)), height: height)
                        .offset(x: x(clip.start))
                        .allowsHitTesting(false)
                }
                ForEach(clips.indices, id: \.self) { index in
                    let clip = clips[index]
                    trimHandle(leading: true, height: height)
                        .offset(x: x(clip.start) - handle)
                        .gesture(DragGesture().onChanged { value in
                            let origin = dragOrigin ?? clip.start
                            dragOrigin = origin
                            model.setClipStart(index, origin + Double(value.translation.width / width) * duration)
                        }.onEnded { _ in dragOrigin = nil })
                        .help("Drag to trim the start of this clip")
                    trimHandle(leading: false, height: height)
                        .offset(x: x(clip.end))
                        .gesture(DragGesture().onChanged { value in
                            let origin = dragOrigin ?? clip.end
                            dragOrigin = origin
                            model.setClipEnd(index, origin + Double(value.translation.width / width) * duration)
                        }.onEnded { _ in dragOrigin = nil })
                        .help("Drag to trim the end of this clip")
                }
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .frame(width: 3, height: height + 8)
                    .offset(x: x(model.playhead) - 1.5, y: -4)
                    .allowsHitTesting(false)
            }
            .coordinateSpace(name: "track")
        }
    }

    /// The cut parts of the recording, between and around the kept clips.
    static func gaps(in clips: [StudioClip], duration: Double) -> [StudioClip] {
        var gaps: [StudioClip] = []
        var cursor = 0.0
        for clip in clips {
            if clip.start > cursor + 0.001 { gaps.append(StudioClip(start: cursor, end: clip.start)) }
            cursor = max(cursor, clip.end)
        }
        if duration > cursor + 0.001 { gaps.append(StudioClip(start: cursor, end: duration)) }
        return gaps
    }

    private var filmstrip: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if model.frames.isEmpty {
                    Color.secondary.opacity(0.2)
                } else {
                    ForEach(model.frames.indices, id: \.self) { index in
                        Image(nsImage: model.frames[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width / CGFloat(model.frames.count), height: proxy.size.height)
                            .clipped()
                    }
                }
            }
        }
    }

    private func trimHandle(leading: Bool, height: CGFloat) -> some View {
        UnevenRoundedRectangle(cornerRadii: leading
                               ? .init(topLeading: 6, bottomLeading: 6)
                               : .init(bottomTrailing: 6, topTrailing: 6), style: .continuous)
            .fill(Color.yellow)
            .frame(width: handle, height: height)
            .overlay {
                Image(systemName: leading ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.black.opacity(0.7))
            }
            .contentShape(Rectangle().inset(by: -6))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }
}

/// Zoom blocks under the filmstrip, on the same time scale. Click to select, drag to move, drag an edge to
/// resize, double-click empty space to add one.
private struct StudioZoomTrack: View {
    @ObservedObject var model: StudioEditorModel
    @State private var dragOrigin: StudioZoom?

    /// Matches the trim handles, so both tracks share one time scale.
    private let inset: CGFloat = 12
    private let edge: CGFloat = 7

    private enum Part { case body, start, end }

    var body: some View {
        GeometryReader { proxy in
            let duration = max(model.sourceDuration, 0.001)
            let width = max(1, proxy.size.width - inset * 2)
            let x = { (seconds: Double) in inset + CGFloat(seconds / duration) * width }
            let height = proxy.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(alignment: .leading) {
                        if model.project.zooms.isEmpty {
                            Text("Double-click to add a zoom")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                        }
                    }
                    .frame(width: width, height: height)
                    .offset(x: inset)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { value in
                        model.addZoom(at: Double((value.location.x) / width) * duration - StudioZoom.addedLength / 2)
                    }.exclusively(before: TapGesture().onEnded { model.selectedZoom = nil }))
                ForEach(model.project.zooms) { zoom in
                    let left = x(zoom.start), right = x(zoom.end)
                    block(zoom, width: max(right - left, 4), height: height)
                        .offset(x: left)
                        .gesture(drag(zoom, part: .body, scale: duration / Double(width)))
                        .overlay(alignment: .leading) { handle(zoom, part: .start, scale: duration / Double(width), height: height).offset(x: left) }
                        .overlay(alignment: .leading) { handle(zoom, part: .end, scale: duration / Double(width), height: height).offset(x: right - edge) }
                }
            }
        }
    }

    private func block(_ zoom: StudioZoom, width: CGFloat, height: CGFloat) -> some View {
        let selected = model.selectedZoom == zoom.id
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.indigo.opacity(selected ? 0.95 : 0.7))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.white : Color.indigo, lineWidth: selected ? 2 : 1)
            }
            .overlay {
                if width > 44 {
                    Label(String(format: "%.2g×", zoom.scale), systemImage: zoom.follows ? "plus.magnifyingglass" : "pin")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectedZoom = zoom.id
                model.selectedClip = nil
                model.tab = .zoom
            }
            .help(zoom.auto ? "Smart Zoom. Drag to move, drag an edge to resize." : "Drag to move, drag an edge to resize.")
    }

    private func handle(_ zoom: StudioZoom, part: Part, scale: Double, height: CGFloat) -> some View {
        Color.clear
            .frame(width: edge, height: height)
            .contentShape(Rectangle())
            .gesture(drag(zoom, part: part, scale: scale))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }

    /// `scale` is seconds per point.
    private func drag(_ zoom: StudioZoom, part: Part, scale: Double) -> some Gesture {
        DragGesture(minimumDistance: 2).onChanged { value in
            let origin = dragOrigin ?? zoom
            dragOrigin = origin
            model.selectedZoom = zoom.id
            model.selectedClip = nil
            let delta = Double(value.translation.width) * scale
            let limit = model.sourceDuration
            var changed = origin
            switch part {
            case .body:
                let start = min(max(0, origin.start + delta), limit - origin.duration)
                changed.start = start
                changed.end = start + origin.duration
            case .start:
                changed.start = min(max(0, origin.start + delta), origin.end - StudioZoom.minimumLength)
            case .end:
                changed.end = max(min(limit, origin.end + delta), origin.start + StudioZoom.minimumLength)
            }
            model.updateZoom(changed)
        }.onEnded { _ in dragOrigin = nil }
    }
}
