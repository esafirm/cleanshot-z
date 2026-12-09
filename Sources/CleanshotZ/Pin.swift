import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Capture helpers

extension CaptureResult {
    /// The capture's file, writing it to a temporary folder first when it isn't on disk yet.
    /// Other apps, Mail and Quick Look need a file.
    func temporaryFile() throws -> URL {
        if let fileURL { return fileURL }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Captures", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url) }
        return url
    }

    /// The capture turned a quarter turn counterclockwise, in the same format and with the same name.
    func rotatedLeft() throws -> CaptureResult {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.emptyImage }
        let width = pixels.width, height = pixels.height
        let space = pixels.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: height, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.emptyImage
        }
        context.translateBy(x: CGFloat(height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rotated = context.makeImage() else { throw CaptureError.emptyImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw CaptureError.emptyImage
        }
        let options = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary : nil
        CGImageDestinationAddImage(destination, rotated, options)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.emptyImage }
        return try CaptureResult(data: output as Data, type: type, filename: filename)
    }
}

/// Apps that can open a file type, the default app first.
enum OpenWith {
    static func apps(for type: UTType) -> [URL] {
        let all = NSWorkspace.shared.urlsForApplications(toOpen: type)
        guard let preferred = NSWorkspace.shared.urlForApplication(toOpen: type) else { return all }
        return [preferred] + all.filter { $0.standardizedFileURL != preferred.standardizedFileURL }
    }

    static func name(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = CGSize(width: 16, height: 16)
        return icon
    }
}

// MARK: - Pin to the screen

/// A screenshot floating above other windows: drag to move, scroll to zoom, right-click for
/// opacity, copy, save and close.
@MainActor
final class PinWindow: NSObject, NSWindowDelegate {
    let result: CaptureResult
    private let panel: PinPanel
    private let content: PinContentView
    private let naturalSize: CGSize
    private(set) var scale: CGFloat = 1
    var onCopy: ((CaptureResult) -> Void)?
    var onSave: ((CaptureResult) -> Void)?
    var onAnnotate: ((CaptureResult) -> Void)?
    var onClose: ((PinWindow) -> Void)?

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var opacity: CGFloat { panel.alphaValue }

    init(result: CaptureResult, on screen: NSScreen?) {
        self.result = result
        let screen = screen ?? NSScreen.main
        let backing = screen?.backingScaleFactor ?? 2
        var size = CGSize(width: result.size.width / backing, height: result.size.height / backing)
        if let visible = screen?.visibleFrame {
            let fit = min(1, visible.width * 0.7 / size.width, visible.height * 0.7 / size.height)
            size = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        }
        naturalSize = size
        panel = PinPanel(contentRect: CGRect(origin: .zero, size: size),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        content = PinContentView(image: result.image)
        super.init()
        panel.title = "Pinned Screenshot"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.contentView = content
        content.owner = self
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
        }
        panel.onKey = { [weak self] event in self?.key(event) ?? false }
    }

    func show() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        panel.close()
    }

    func setOpacity(_ value: CGFloat) {
        panel.alphaValue = value
    }

    /// Zooms around the window's center, between a fifth and four times the natural size.
    func zoom(to value: CGFloat) {
        scale = min(max(value, 0.2), 4)
        let frame = panel.frame
        let size = CGSize(width: (naturalSize.width * scale).rounded(), height: (naturalSize.height * scale).rounded())
        panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        content.flashZoom(scale)
    }

    func copyImage() { onCopy?(result) }
    func save() { onSave?(result) }
    func annotate() {
        onAnnotate?(result)
        close()
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("c", .command): copyImage()
        case ("s", .command): save()
        case ("w", .command): close()
        case ("=", .command), ("+", .command): zoom(to: scale * 1.25)
        case ("-", .command): zoom(to: scale / 1.25)
        case ("0", .command): zoom(to: 1)
        default:
            guard event.keyCode == 53 else { return false }
            close()
        }
        return true
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Copy", key: "c") { $0.copyImage() })
        menu.addItem(item("Save", key: "s") { $0.save() })
        menu.addItem(item("Open Annotation Tool…") { $0.annotate() })
        menu.addItem(.separator())
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let levels = NSMenu()
        for level in [1, 0.75, 0.5, 0.25] as [CGFloat] {
            let entry = item("\(Int(level * 100))%") { $0.setOpacity(level) }
            entry.state = abs(panel.alphaValue - level) < 0.01 ? .on : .off
            levels.addItem(entry)
        }
        opacity.submenu = levels
        menu.addItem(opacity)
        menu.addItem(item("Actual Size", key: "0") { $0.zoom(to: 1) })
        menu.addItem(.separator())
        menu.addItem(item("Close", key: "w") { $0.close() })
        return menu
    }

    private func item(_ title: String, key: String = "", action: @escaping (PinWindow) -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, keyEquivalent: key) { [weak self] in
            if let self { action(self) }
        }
        return item
    }

    func windowWillClose(_ notification: Notification) {
        onClose?(self)
        onClose = nil
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

private final class PinPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKey?(event) == true || super.performKeyEquivalent(with: event)
    }
}

/// Draws the pinned image with a hairline border, a close button on hover and a zoom readout.
private final class PinContentView: NSView {
    let image: NSImage
    weak var owner: PinWindow?
    private var hovering = false { didSet { needsDisplay = true } }
    private var zoomLabel: String? { didSet { needsDisplay = true } }
    private var zoomTimer: Timer?
    private var closeRect: CGRect { CGRect(x: 8, y: bounds.height - 30, width: 22, height: 22) }

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
        NSColor.black.withAlphaComponent(0.25).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        border.lineWidth = 1
        border.stroke()
        if hovering {
            let circle = NSBezierPath(ovalIn: closeRect)
            NSColor.white.withAlphaComponent(0.92).setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(0.15).setStroke()
            circle.stroke()
            let cross = NSBezierPath()
            let inset = closeRect.insetBy(dx: 7.5, dy: 7.5)
            cross.move(to: CGPoint(x: inset.minX, y: inset.minY))
            cross.line(to: CGPoint(x: inset.maxX, y: inset.maxY))
            cross.move(to: CGPoint(x: inset.minX, y: inset.maxY))
            cross.line(to: CGPoint(x: inset.maxX, y: inset.minY))
            cross.lineWidth = 1.8
            cross.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.75).setStroke()
            cross.stroke()
        }
        if let zoomLabel {
            let text = NSAttributedString(string: zoomLabel, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let size = text.size()
            let pill = CGRect(x: bounds.midX - size.width / 2 - 10, y: bounds.midY - 13, width: size.width + 20, height: 26)
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 13, yRadius: 13).fill()
            text.draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - size.height / 2))
        }
    }

    func flashZoom(_ scale: CGFloat) {
        zoomLabel = "\(Int((scale * 100).rounded()))%"
        zoomTimer?.invalidate()
        zoomTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoomLabel = nil }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if hovering, closeRect.insetBy(dx: -3, dy: -3).contains(point) {
            owner?.close()
            return
        }
        if event.clickCount == 2 {
            owner?.annotate()
            return
        }
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let owner else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        owner.zoom(to: owner.scale * (1 + delta))
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner?.menu() }
}
