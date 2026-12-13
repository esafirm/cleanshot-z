import AppKit

// AVCaptureSession is safe to start and stop from its own serial queue, as Apple documents, so its captures there are fine.
@preconcurrency import AVFoundation

/// The floating camera bubble shown while recording, like CleanShot's webcam overlay.
/// Unlike the rest of the app's windows, it's included in display recordings, except in Studio Mode,
/// where the camera is recorded to its own file instead.
@MainActor
final class CameraBubble: NSObject {
    enum Shape: String, CaseIterable { case circle = "Circle", square = "Square" }
    enum Size: String, CaseIterable {
        case small = "Small", medium = "Medium", large = "Large"
        var points: CGFloat { switch self { case .small: 150; case .medium: 210; case .large: 300 } }
    }

    private let session = AVCaptureSession()
    /// Starting, stopping and recording all run here, in order, off the main thread.
    private let queue = DispatchQueue(label: "Camera session", qos: .userInitiated)
    private var recorder: CameraRecorder?
    private let panel: CameraPanel
    private let view: CameraView
    private var shape: Shape {
        didSet { UserDefaults.standard.set(shape.rawValue, forKey: "cameraShape"); layout() }
    }

    private var size: Size {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "cameraSize"); layout() }
    }

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    /// Fails when there's no camera or it can't be opened.
    init?(device: AVCaptureDevice? = AVCaptureDevice.default(for: .video)) {
        guard let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return nil }
        session.addInput(input)
        shape = UserDefaults.standard.string(forKey: "cameraShape").flatMap(Shape.init) ?? .circle
        size = UserDefaults.standard.string(forKey: "cameraSize").flatMap(Size.init) ?? .medium
        view = CameraView(session: session)
        panel = CameraPanel(contentRect: CGRect(x: 0, y: 0, width: 210, height: 210),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.configureOverlay(title: "Camera", behavior: NSPanel.everySpace)
        panel.isMovableByWindowBackground = true
        panel.contentView = view
        view.menuProvider = { [weak self] in self?.menu() }
        layout()
    }

    /// Shows the bubble in the bottom-right corner of `area`, given in screen coordinates.
    func show(in area: CGRect) {
        let side = size.points
        panel.setFrameOrigin(CGPoint(x: area.maxX - side - 28, y: area.minY + 28))
        panel.fadeIn()
        let session = session
        queue.async { session.startRunning() }
    }

    func close() {
        panel.orderOut(nil)
        let session = session
        queue.async { session.stopRunning() }
    }

    /// Records the camera to `url`, without sound. Returns false when it's already recording.
    func startRecording(to url: URL) -> Bool {
        guard recorder == nil else { return false }
        let recorder = CameraRecorder(session: session, queue: queue)
        self.recorder = recorder
        recorder.start(to: url)
        return true
    }

    func pauseRecording() { recorder?.pause() }
    func resumeRecording() { recorder?.resume() }

    /// Host clock time when the camera file started, once it has.
    var recordingStart: Double? { recorder?.startTime }

    /// Finishes the camera file. Returns the file, or nil when nothing was recorded.
    func stopRecording() async -> URL? {
        guard let recorder else { return nil }
        self.recorder = nil
        return await recorder.stop()
    }

    private func layout() {
        let side = size.points
        var frame = panel.frame
        frame.origin.y += frame.height - side
        frame.size = CGSize(width: side, height: side)
        panel.setFrame(frame, display: true)
        view.cornerFraction = shape == .circle ? 0.5 : 0.18
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        for item in Shape.allCases {
            let entry = NSMenuItem(title: item.rawValue, action: #selector(pickShape(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.rawValue
            entry.state = item == shape ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        for item in Size.allCases {
            let entry = NSMenuItem(title: item.rawValue, action: #selector(pickSize(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.rawValue
            entry.state = item == size ? .on : .off
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func pickShape(_ sender: NSMenuItem) {
        if let value = (sender.representedObject as? String).flatMap(Shape.init) { shape = value }
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        if let value = (sender.representedObject as? String).flatMap(Size.init) { size = value }
    }
}

private final class CameraPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// Mirrored camera preview with a white border and soft shadow. Drag to move, right-click for shape and size.
private final class CameraView: NSView {
    private let preview: AVCaptureVideoPreviewLayer
    private let clip = CALayer()
    var menuProvider: (() -> NSMenu?)?
    var cornerFraction: CGFloat = 0.5 { didSet { needsLayout = true } }

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        preview.videoGravity = .resizeAspectFill
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        clip.masksToBounds = true
        clip.borderColor = NSColor.white.cgColor
        clip.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        clip.addSublayer(preview)
        layer?.addSublayer(clip)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)
    }

    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = bounds.insetBy(dx: 12, dy: 12)
        clip.frame = inset
        clip.cornerRadius = inset.width * cornerFraction
        clip.borderWidth = 4
        preview.frame = clip.bounds
        layer?.shadowPath = CGPath(roundedRect: inset, cornerWidth: clip.cornerRadius, cornerHeight: clip.cornerRadius, transform: nil)
        CATransaction.commit()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Writes the camera session to a movie file for Studio Mode. Session changes run on the session's queue.
private final class CameraRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let session: AVCaptureSession
    private let queue: DispatchQueue
    private let output = AVCaptureMovieFileOutput()
    private let lock = NSLock()
    private var started: Double?
    private var finished: CheckedContinuation<URL?, Never>?
    private var result: URL??

    init(session: AVCaptureSession, queue: DispatchQueue) {
        self.session = session
        self.queue = queue
    }

    var startTime: Double? { lock.withLock { started } }

    func start(to url: URL) {
        queue.async { [self] in
            session.beginConfiguration()
            let added = session.canAddOutput(output)
            if added { session.addOutput(output) }
            session.commitConfiguration()
            guard added else {
                complete(nil)
                return
            }
            // The session may still be starting. The output waits for it.
            output.startRecording(to: url, recordingDelegate: self)
        }
    }

    func pause() { queue.async { [self] in if output.isRecording { output.pauseRecording() } } }
    func resume() { queue.async { [self] in if output.isRecordingPaused { output.resumeRecording() } } }

    /// Finishes the file and detaches the output. Gives up after a few seconds.
    func stop() async -> URL? {
        let url = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            lock.withLock {
                if let result {
                    continuation.resume(returning: result)
                } else {
                    finished = continuation
                }
            }
            queue.async { [self] in
                if output.isRecording { output.stopRecording() } else if startTime == nil { complete(nil) }
            }
            queue.asyncAfter(deadline: .now() + 5) { [self] in complete(nil) }
        }
        queue.async { [self] in
            session.beginConfiguration()
            session.removeOutput(output)
            session.commitConfiguration()
        }
        return url
    }

    private func complete(_ url: URL?) {
        let continuation: CheckedContinuation<URL?, Never>? = lock.withLock {
            guard result == nil else { return nil }
            result = .some(url)
            defer { finished = nil }
            return finished
        }
        continuation?.resume(returning: url)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        let now = CACurrentMediaTime()
        lock.withLock { if started == nil { started = now } }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: (any Error)?) {
        // An error can still leave a playable file, for example when the session stopped first.
        let size = (try? outputFileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let usable = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        complete(usable && size > 0 ? outputFileURL : nil)
    }
}
