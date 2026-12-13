import AppKit
import Carbon

/// A screenshot floating above other windows: drag to move, pinch to zoom, scroll to fade, right-click for
/// opacity, copy, save and close.
@MainActor
final class PinWindow: NSObject, NSWindowDelegate {
    let result: CaptureResult
    private let panel: CapturePanel
    private let content: PinContentView
    private let naturalSize: CGSize
    private(set) var scale: CGFloat = 1
    var onCopy: ((CaptureResult) -> Void)?
    var onSave: ((CaptureResult) -> Void)?
    var onAnnotate: ((CaptureResult) -> Void)?
    var onClose: ((PinWindow) -> Void)?

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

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
        panel = CapturePanel.overlay(CGRect(origin: .zero, size: size), title: "Pinned Screenshot",
                                     behavior: NSPanel.everySpace, shadow: true)
        content = PinContentView(image: result.image)
        super.init()
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.delegate = self
        panel.contentView = content
        content.owner = self
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
        }
        panel.onKey = { [weak self] event in self?.key(event) ?? false }
    }

    func show() {
        panel.fadeIn(makeKey: true)
    }

    func close() {
        panel.fadeOut { [weak self] in self?.panel.close() }
    }

    var opacity: CGFloat { panel.alphaValue }

    /// Fades the image, down to a tenth so it never disappears completely.
    func setOpacity(_ value: CGFloat, flash: Bool = false) {
        panel.alphaValue = min(max(value, 0.1), 1)
        if flash { content.flash("Opacity \(Int((panel.alphaValue * 100).rounded()))%") }
    }

    /// Zooms around the window's center, between a fifth and four times the natural size.
    func zoom(to value: CGFloat) {
        scale = min(max(value, 0.2), 4)
        let frame = panel.frame
        let size = CGSize(width: (naturalSize.width * scale).rounded(), height: (naturalSize.height * scale).rounded())
        panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        content.flash("\(Int((scale * 100).rounded()))%")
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
            guard Int(event.keyCode) == kVK_Escape else { return false }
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
        ClosureMenuItem(title: title, keyEquivalent: key) { [weak self] in
            if let self { action(self) }
        }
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

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

/// Draws the pinned image with a hairline border, a close button on hover and a zoom or opacity readout.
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

    func flash(_ label: String) {
        zoomLabel = label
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

    /// Pinching zooms.
    override func magnify(with event: NSEvent) {
        guard let owner else { return }
        owner.zoom(to: owner.scale * (1 + event.magnification))
    }

    /// Sliding up makes the image more solid and sliding down fades it, following the fingers whether natural
    /// scrolling is on or off. With Command held, a mouse wheel zooms instead, since a mouse can't pinch.
    override func scrollWheel(with event: NSEvent) {
        guard let owner, event.momentumPhase.isEmpty else { return }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        if event.modifierFlags.contains(.command) {
            owner.zoom(to: owner.scale * (1 + step))
            return
        }
        let down = step * (event.isDirectionInvertedFromDevice ? 1 : -1)
        owner.setOpacity(owner.opacity - down, flash: true)
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner?.menu() }
}
