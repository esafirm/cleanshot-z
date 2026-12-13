import AppKit
import AVFoundation
import AVKit
import SwiftUI

/// State for the video editor: trim range, playback, and the export options applied on Save.
@MainActor
final class VideoEditorModel: ObservableObject {
    let video: VideoPreview
    let player: AVPlayer
    let duration: Double
    @Published var start: Double = 0
    @Published var end: Double
    @Published private(set) var playhead: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var frames: [NSImage] = []
    @Published private(set) var hasAudio = false
    @Published private(set) var pixelSize: CGSize?
    @Published private(set) var exporting = false
    @Published var compresses = false
    @Published var reduction: Double
    @Published var halfResolution = false
    @Published var format: RecordingFormat = .video
    /// Encodes HEVC instead of H.264 when saving a video.
    @Published var hevc = false

    enum SaveKind: Hashable { case h264, hevc, gif }

    /// The format and codec as one choice, for the format picker.
    var saveKind: SaveKind {
        get { format == .gif ? .gif : (hevc ? .hevc : .h264) }
        set {
            format = newValue == .gif ? .gif : .video
            hevc = newValue == .hevc
        }
    }
    @Published var includeAudio = true {
        didSet { player.isMuted = !includeAudio }
    }
    private var observer: Any?

    /// Shortest clip the trim handles allow, in seconds.
    static let minimumLength = 0.5

    init(video: VideoPreview, reduction: Double) {
        self.video = video
        self.reduction = reduction
        duration = max(Self.minimumLength, video.duration ?? 1)
        end = duration
        player = AVPlayer(url: video.url)
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        Task { await load() }
    }

    var length: Double { end - start }
    var isTrimmed: Bool { start > 0.01 || end < duration - 0.01 }
    /// Nothing to re-encode: Save keeps the original file.
    var isUnchanged: Bool { format == .video && !hevc && !isTrimmed && !compresses && !halfResolution && (includeAudio || !hasAudio) }

    /// The export size before compression, used for the estimate in the compression popover.
    var uncompressedBytes: Int? {
        video.fileSize.map { Int(Double($0) * length / duration * (halfResolution ? Compressor.halfResolutionBitrate : 1)) }
    }

    var options: Compressor.VideoOptions {
        var options = Compressor.VideoOptions()
        options.reduction = compresses ? reduction : 0
        options.halfResolution = halfResolution
        options.includeAudio = includeAudio
        options.hevc = hevc
        if isTrimmed {
            options.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                            end: CMTime(seconds: end, preferredTimescale: 600))
        }
        return options
    }

    private func load() async {
        let asset = AVURLAsset(url: video.url)
        hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            pixelSize = CGSize(width: abs(rect.width), height: abs(rect.height))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let count = 12
        var images: [NSImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image else { continue }
            images.append(NSImage(cgImage: frame, size: .zero))
        }
        frames = images
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        isPlaying = player.timeControlStatus != .paused
        if isPlaying, seconds >= end {
            player.pause()
            isPlaying = false
            seek(to: end)
            return
        }
        playhead = seconds
    }

    func togglePlayback() {
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        // Play the trimmed range, restarting from its start once the end was reached.
        if playhead < start || playhead >= end - 0.05 { seek(to: start) }
        player.play()
        isPlaying = true
    }

    func seek(to seconds: Double) {
        playhead = min(max(seconds, 0), duration)
        player.seek(to: CMTime(seconds: playhead, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setStart(_ value: Double) {
        start = min(max(0, value), end - Self.minimumLength)
        seek(to: start)
    }

    func setEnd(_ value: Double) {
        end = max(min(duration, value), start + Self.minimumLength)
        seek(to: end)
    }

    func resetTrim() {
        start = 0
        end = duration
    }

    func setExporting(_ value: Bool) {
        exporting = value
        if value { player.pause() }
    }

    func tearDown() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }
}

/// The recording editor, CleanShot style: trim on a filmstrip, pick quality, resolution and audio, then Save.
/// Saving writes a new "(edited)" file next to the recording and keeps the original.
@MainActor
final class VideoEditorWindow: NSObject, NSWindowDelegate {
    enum Outcome {
        case saved(URL)
        case closed
    }

    let model: VideoEditorModel
    private let window: NSWindow
    /// Where to save, given the file extension.
    private let destination: (String) -> URL
    private var outcome: Outcome?
    var onFinish: ((Outcome) -> Void)?

    init(video: VideoPreview, reduction: Double, destination: @escaping (String) -> URL) {
        model = VideoEditorModel(video: video, reduction: reduction)
        self.destination = destination
        let visible = NSScreen.atPointer?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: min(960, visible.width * 0.9), height: min(680, visible.height * 0.9))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = video.url.deletingPathExtension().lastPathComponent
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 860, height: 480)
        window.delegate = self
        window.contentView = NSHostingView(rootView: VideoEditorView(model: model, save: { [weak self] in self?.save() }))
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func save() {
        guard !model.exporting else { return }
        if model.isUnchanged {
            outcome = .closed
            window.close()
            return
        }
        let format = model.format
        let url = destination(format == .gif ? "gif" : "mp4")
        let options = model.options
        model.setExporting(true)
        Task {
            do {
                if format == .gif {
                    try await GIFEncoder.convert(model.video.url, to: url, maxDimension: options.halfResolution ? 640 : GIFEncoder.defaultMaxDimension,
                                                 timeRange: options.timeRange)
                } else {
                    try await Compressor.exportVideo(from: model.video.url, to: url, options: options)
                }
                outcome = .saved(url)
                model.setExporting(false)
                window.close()
            } catch {
                model.setExporting(false)
                try? FileManager.default.removeItem(at: url)
                let alert = NSAlert()
                alert.messageText = "Couldn’t export the recording"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window) { _ in }
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !model.exporting }

    func windowWillClose(_ notification: Notification) {
        model.tearDown()
        onFinish?(outcome ?? .closed)
        onFinish = nil
    }
}

private struct VideoEditorView: View {
    @ObservedObject var model: VideoEditorModel
    let save: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let poster = model.video.thumbnail {
                    Image(nsImage: poster).resizable().scaledToFit()
                }
                PlayerSurface(player: model.player)
            }
                // The title bar's safe area already keeps the video below the title.
                .padding(.top, 12)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            VStack(spacing: 12) {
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
                    TrimTimeline(model: model)
                        .frame(height: 48)
                }
                controls
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .disabled(model.exporting)
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(verbatim: "\(clock(model.start)) – \(clock(model.end))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if model.isTrimmed {
                    Button("Reset", action: model.resetTrim)
                        .buttonStyle(.link)
                        .font(.callout)
                        .fixedSize()
                        .help("Use the whole recording")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Picker("Format", selection: $model.saveKind) {
                    Text("MP4").tag(VideoEditorModel.SaveKind.h264)
                    Text("HEVC").tag(VideoEditorModel.SaveKind.hevc)
                    Text("GIF").tag(VideoEditorModel.SaveKind.gif)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Save as an H.264 video, a smaller HEVC video, or a looping GIF without sound")
                CompressionControl(enabled: $model.compresses, reduction: $model.reduction,
                                   originalBytes: model.uncompressedBytes,
                                   note: "Re-encodes the video as \(model.hevc ? "HEVC" : "H.264") at a lower bitrate.")
                    .fixedSize()
                    .disabled(model.format == .gif)
                Picker("Resolution", selection: $model.halfResolution) {
                    Text(resolutionLabel(1)).tag(false)
                    Text(resolutionLabel(0.5)).tag(true)
                }
                .labelsHidden()
                .fixedSize()
                .help("Output resolution. Half turns a Retina recording into its 1x size.")
                Toggle(isOn: $model.includeAudio) {
                    Image(systemName: model.includeAudio && model.hasAudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .frame(width: 18)
                }
                .toggleStyle(.button)
                .disabled(!model.hasAudio || model.format == .gif)
                .help(model.hasAudio ? (model.includeAudio ? "Remove audio" : "Keep audio") : "This recording has no audio")
            }

            HStack(spacing: 8) {
                if model.exporting {
                    ProgressView().controlSize(.small)
                    Text("Exporting…").foregroundStyle(.secondary)
                }
                Button("Save", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .help("Save the edited recording next to the original (⌘S)")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func resolutionLabel(_ scale: Double) -> String {
        let name = scale == 1 ? "Original" : "Half"
        guard let size = model.pixelSize else { return name }
        return "\(name) · \(Int(size.width * scale) / 2 * 2) × \(Int(size.height * scale) / 2 * 2)"
    }

    private func clock(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

/// Filmstrip with yellow trim handles and a draggable playhead.
private struct TrimTimeline: View {
    @ObservedObject var model: VideoEditorModel
    @State private var dragOrigin: Double?

    private let handle: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - handle * 2
            let x = { (seconds: Double) in handle + CGFloat(seconds / model.duration) * width }
            let seconds = { (location: CGFloat) in Double((location - handle) / width) * model.duration }
            ZStack(alignment: .topLeading) {
                filmstrip
                    .frame(width: width, height: proxy.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: handle)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        model.seek(to: min(max(seconds(value.location.x - handle), model.start), model.end))
                    })
                // Dim what's trimmed away.
                Color.black.opacity(0.55)
                    .frame(width: max(0, x(model.start) - handle), height: proxy.size.height)
                    .offset(x: handle)
                    .allowsHitTesting(false)
                Color.black.opacity(0.55)
                    .frame(width: max(0, x(model.duration) - x(model.end)), height: proxy.size.height)
                    .offset(x: x(model.end))
                    .allowsHitTesting(false)
                // Selection frame.
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: x(model.end) - x(model.start) + handle * 2, height: proxy.size.height)
                    .offset(x: x(model.start) - handle)
                    .allowsHitTesting(false)
                trimHandle(chevron: "chevron.compact.left", height: proxy.size.height)
                    .offset(x: x(model.start) - handle)
                    .gesture(DragGesture().onChanged { value in
                        let origin = dragOrigin ?? model.start
                        dragOrigin = origin
                        model.setStart(origin + Double(value.translation.width / width) * model.duration)
                    }.onEnded { _ in dragOrigin = nil })
                    .help("Drag to trim the start")
                trimHandle(chevron: "chevron.compact.right", height: proxy.size.height)
                    .offset(x: x(model.end))
                    .gesture(DragGesture().onChanged { value in
                        let origin = dragOrigin ?? model.end
                        dragOrigin = origin
                        model.setEnd(origin + Double(value.translation.width / width) * model.duration)
                    }.onEnded { _ in dragOrigin = nil })
                    .help("Drag to trim the end")
                // Playhead.
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .frame(width: 3, height: proxy.size.height + 8)
                    .offset(x: x(model.playhead) - 1.5, y: -4)
                    .allowsHitTesting(false)
            }
        }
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

    private func trimHandle(chevron: String, height: CGFloat) -> some View {
        UnevenRoundedRectangle(cornerRadii: chevron.hasSuffix("left")
                               ? .init(topLeading: 6, bottomLeading: 6)
                               : .init(bottomTrailing: 6, topTrailing: 6), style: .continuous)
            .fill(Color.yellow)
            .frame(width: handle, height: height)
            .overlay {
                Image(systemName: chevron)
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.black.opacity(0.7))
            }
            .contentShape(Rectangle().inset(by: -6))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }
}

/// The video itself, without AVKit's own controls.
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        // Let the poster frame behind show until the first video frame draws.
        view.wantsLayer = true
        view.layer?.backgroundColor = .clear
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
