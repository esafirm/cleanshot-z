import AppKit
import AVKit
import AVFoundation

struct VideoPreview {
    let url: URL
    let thumbnail: NSImage?
    let duration: TimeInterval?
    let isPlayable: Bool
    let fileSize: Int?
    /// The Studio project the video belongs to, for a Studio recording.
    var project: URL? = nil

    @MainActor
    static func load(_ url: URL) async -> Self {
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration).seconds
        let playable = (try? await asset.load(.isPlayable)) == true
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 400)
        let frame = try? await generator.image(at: .zero).image
        return Self(url: url, thumbnail: frame.map { NSImage(cgImage: $0, size: .zero) },
                    duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    isPlayable: playable,
                    fileSize: try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    var durationLabel: String? {
        duration.map {
            Duration.seconds($0).formatted(.time(pattern: .minuteSecond))
        }
    }
}

@MainActor
final class RecordingPlayer: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var player: AVPlayer?
    private var startup: Task<Void, Never>?

    func play(_ video: VideoPreview) {
        guard video.isPlayable else { return }
        player?.pause()
        startup?.cancel()

        let window = self.window ?? NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 768, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        if self.window == nil { window.center() }
        self.window = window
        window.title = video.url.lastPathComponent

        let player = AVPlayer(url: video.url)
        self.player = player
        let view = AVPlayerView(frame: window.contentView?.bounds ?? .zero)
        view.controlsStyle = .floating
        view.player = player
        window.contentView = view
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        player.play()

        startup = Task { @MainActor [weak window, weak player] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let player, window != nil,
                      let item = player.currentItem else { return }
                if player.timeControlStatus == .playing || player.currentTime().seconds > 0 { return }
                if item.status == .failed { break }
            }
            guard !Task.isCancelled, let window, window.isVisible, let player else { return }
            player.pause()
            let alert = NSAlert()
            alert.messageText = "The recording couldn’t start playing"
            alert.informativeText = player.currentItem?.error?.localizedDescription ?? "The video didn’t start. You can locate the saved file in Finder."
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "Close")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting([video.url])
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        startup?.cancel()
        player?.pause()
        player = nil
        window = nil
    }
}
