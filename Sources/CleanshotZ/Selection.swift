import AppKit
import ScreenCaptureKit

enum SelectionMode { case area, window }

final class CapturePanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor
final class Selection {
    private var panels: [CapturePanel] = []
    private var views: [SelectionView] = []
    private var mode: SelectionMode
    private let isRecording: Bool
    var windows: [SCWindow] = [] {
        didSet { views.forEach { $0.needsDisplay = true } }
    }
    var loadingWindows = true
    var onFinish: ((CaptureSource?, NSScreen?, Bool) -> Void)?

    init(mode: SelectionMode, isRecording: Bool) {
        self.mode = mode
        self.isRecording = isRecording
    }

    func show() -> Bool {
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            let panel = CapturePanel(contentRect: screen.frame,
                                     styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovable = false
            panel.isMovableByWindowBackground = false
            panel.title = "Capture Selection"
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            panel.setFrame(screen.frame, display: false)
            let view = SelectionView(screen: screen, displayID: id, mode: mode, isRecording: isRecording)
            view.selection = self
            panel.contentView = view
            panel.onKey = { [weak self] event in
                guard let self else { return false }
                if event.keyCode == 53 { complete(nil); return true }
                if event.keyCode == 49, !event.isARepeat {
                    if let activeDrag = views.first(where: { $0.isDragging }) {
                        activeDrag.beginMoving()
                    } else {
                        setMode(mode == .area ? .window : .area)
                    }
                    return true
                }
                if event.keyCode == 49 { return true }
                return false
            }
            views.append(view)
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(NSEvent.mouseLocation) {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
        }
        return !panels.isEmpty
    }

    private func setMode(_ mode: SelectionMode) {
        self.mode = mode
        for view in views {
            view.mode = mode
            view.window?.invalidateCursorRects(for: view)
            view.needsDisplay = true
        }
    }

    func complete(_ source: CaptureSource?, screen: NSScreen? = nil, copy: Bool = false) {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        let finish = onFinish
        onFinish = nil
        finish?(source, screen, copy)
    }

    func window(at point: CGPoint, display: CGDirectDisplayID) -> SCWindow? {
        let frame = CGDisplayBounds(display)
        let global = CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        return windows.first { $0.frame.contains(global) }
    }
}

@MainActor
final class SelectionView: NSView {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    private let isRecording: Bool
    weak var selection: Selection?
    var mode: SelectionMode
    private var start: CGPoint?
    private var dragRect: CGRect = .zero
    private var initialMove: (point: CGPoint, rect: CGRect)?
    private var cursor: CGPoint = .zero
    private var tracking: NSTrackingArea?
    private var showsHint = true

    init(screen: NSScreen, displayID: CGDirectDisplayID, mode: SelectionMode, isRecording: Bool) {
        self.screen = screen
        self.displayID = displayID
        self.mode = mode
        self.isRecording = isRecording
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isDragging: Bool { start != nil }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .area ? .crosshair : .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { needsDisplay = true }
    override func mouseEntered(with event: NSEvent) { needsDisplay = true }
    override func mouseExited(with event: NSEvent) { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        cursor = convert(event.locationInWindow, from: nil)
        if mode == .window {
            if let candidate = selection?.window(at: cursor, display: displayID) {
                selection?.complete(.window(candidate), screen: screen, copy: event.modifierFlags.contains(.control))
            }
            return
        }
        start = cursor
        dragRect = .zero
        showsHint = false
        needsDisplay = true
    }

    func beginMoving() {
        guard initialMove == nil, !dragRect.isEmpty else { return }
        initialMove = (cursor, dragRect)
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, initialMove != nil else {
            super.keyUp(with: event)
            return
        }
        if let start {
            let x = cursor.x < start.x ? dragRect.maxX : dragRect.minX
            let y = cursor.y < start.y ? dragRect.maxY : dragRect.minY
            self.start = CGPoint(x: x, y: y)
        }
        initialMove = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        cursor = convert(event.locationInWindow, from: nil)
        if let moving = initialMove {
            let x = moving.rect.minX + cursor.x - moving.point.x
            let y = moving.rect.minY + cursor.y - moving.point.y
            dragRect.origin = CGPoint(
                x: min(max(x, bounds.minX), bounds.maxX - dragRect.width),
                y: min(max(y, bounds.minY), bounds.maxY - dragRect.height)
            )
        } else {
            dragRect = selectionRect(from: start, to: cursor, in: bounds)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        initialMove = nil
        guard !dragRect.isNull, dragRect.width >= 2, dragRect.height >= 2 else {
            dragRect = .zero
            showsHint = true
            needsDisplay = true
            return
        }
        selection?.complete(.display(displayID, dragRect.integral.intersection(bounds)),
                            screen: screen, copy: event.modifierFlags.contains(.control))
    }

    override func rightMouseDown(with event: NSEvent) { selection?.complete(nil) }

    override func draw(_ dirtyRect: NSRect) {
        let rect: CGRect
        let pointer = NSEvent.mouseLocation
        if mode == .window,
           screen.frame.contains(pointer),
           let window = selection?.window(at: CGPoint(x: pointer.x - screen.frame.minX,
                                                        y: screen.frame.maxY - pointer.y),
                                          display: displayID) {
            let display = CGDisplayBounds(displayID)
            rect = window.frame.offsetBy(dx: -display.minX, dy: -display.minY).intersection(bounds)
        } else {
            rect = mode == .area ? dragRect : .zero
        }

        let shade = NSBezierPath(rect: bounds)
        if !rect.isEmpty { shade.appendRect(rect) }
        shade.windingRule = .evenOdd
        // Keep the cutout hit-testable as the pointer crosses the selected region.
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
        NSColor.black.withAlphaComponent(0.27).setFill()
        shade.fill()

        if mode == .area, start == nil, screen.frame.contains(pointer) {
            drawCrosshair(at: CGPoint(x: pointer.x - screen.frame.minX, y: screen.frame.maxY - pointer.y))
        }

        if !rect.isEmpty {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.stroke()
            if mode == .area {
                let scale = screen.backingScaleFactor
                let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded()))"
                drawBadge(isRecording ? "Release to record  •  \(size)" : size,
                          center: rect.midX, top: min(rect.maxY + 7, bounds.maxY - 31))
            }
        } else if showsHint && screen.frame.contains(pointer) {
            let instruction: String
            if mode == .area {
                instruction = isRecording
                    ? "Drag an area to record  •  Space for windows  •  Esc to cancel"
                    : "Drag to capture  •  Space for windows  •  Esc to cancel"
            } else if selection?.loadingWindows == true {
                instruction = "Finding windows…"
            } else {
                instruction = isRecording
                    ? "Click a window to record  •  Space for area  •  Esc to cancel"
                    : "Click a window to capture  •  Space for area  •  Esc to cancel"
            }
            drawBadge(instruction, center: bounds.midX, top: bounds.maxY - 85)
        }
    }

    private func drawBadge(_ text: String, center: CGFloat, top: CGFloat) {
        let label = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ])
        let size = label.size()
        let width = size.width + 20
        let x = min(max(center - width / 2, 4), bounds.maxX - width - 4)
        let plate = CGRect(x: x, y: top, width: width, height: size.height + 10)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 8, yRadius: 8).fill()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        NSBezierPath(roundedRect: plate.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5).stroke()
        label.draw(at: CGPoint(x: x + 10, y: top + 5))
    }

    /// Thin full-screen guides through the pointer, with its position in pixels.
    private func drawCrosshair(at point: CGPoint) {
        let lines = NSBezierPath()
        lines.move(to: CGPoint(x: bounds.minX, y: point.y.rounded() + 0.5))
        lines.line(to: CGPoint(x: bounds.maxX, y: point.y.rounded() + 0.5))
        lines.move(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.minY))
        lines.line(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.maxY))
        lines.lineWidth = 1
        NSColor.black.withAlphaComponent(0.35).setStroke()
        lines.stroke()
        NSColor.white.withAlphaComponent(0.55).setStroke()
        lines.setLineDash([4, 4], count: 2, phase: 0)
        lines.stroke()

        let scale = screen.backingScaleFactor
        let label = NSAttributedString(string: "\(Int(point.x * scale))\n\(Int(point.y * scale))", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
        ])
        let size = label.size()
        var origin = CGPoint(x: point.x + 10, y: point.y + 10)
        if origin.x + size.width + 10 > bounds.maxX { origin.x = point.x - size.width - 18 }
        if origin.y + size.height + 6 > bounds.maxY { origin.y = point.y - size.height - 14 }
        let plate = CGRect(origin: origin, size: CGSize(width: size.width + 8, height: size.height + 4))
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 4, yRadius: 4).fill()
        label.draw(at: CGPoint(x: origin.x + 4, y: origin.y + 2))
    }
}
