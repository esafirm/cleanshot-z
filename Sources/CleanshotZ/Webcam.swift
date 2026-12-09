import AppKit
import AVFoundation

/// The floating camera bubble shown while recording, like CleanShot's webcam overlay.
/// Unlike the rest of the app's windows, it's included in display recordings.
@MainActor
final class CameraBubble: NSObject {
    enum Shape: String, CaseIterable { case circle = "Circle", square = "Square" }
    enum Size: String, CaseIterable {
        case small = "Small", medium = "Medium", large = "Large"
        var points: CGFloat { switch self { case .small: 150; case .medium: 210; case .large: 300 } }
    }

    private let session = AVCaptureSession()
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
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = "Camera"
        panel.contentView = view
        view.menuProvider = { [weak self] in self?.menu() }
        layout()
    }

    /// Shows the bubble in the bottom-right corner of `area`, given in screen coordinates.
    func show(in area: CGRect) {
        let side = size.points
        panel.setFrameOrigin(CGPoint(x: area.maxX - side - 28, y: area.minY + 28))
        panel.orderFrontRegardless()
        let session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    func close() {
        panel.orderOut(nil)
        let session = session
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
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
