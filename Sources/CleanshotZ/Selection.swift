import Carbon
import AppKit
import ScreenCaptureKit

enum SelectionMode { case area, window }

/// What a selection is for. Recordings let a plain click pick the whole screen.
enum CapturePurpose { case screenshot, recording, ocr, scrolling }

/// Shapes an area drag, from the aspect menu in the capture picker.
enum SelectionConstraint: Equatable {
    case free
    case ratio(CGFloat)
    /// A fixed size in points that follows the pointer. A click places it.
    case fixed(CGSize)
}

struct SelectionOptions {
    var purpose: CapturePurpose = .screenshot
    var constraint: SelectionConstraint = .free
    /// Shows a still image of the screen while selecting, and captures from it.
    var freeze = false
    var magnifier = false
}

struct SelectionResult {
    let source: CaptureSource
    let screen: NSScreen
    let copy: Bool
    /// The selected area in display points, top-left origin. Nil for windows.
    let area: CGRect?
    /// The selected pixels from the frozen screen, when the screen was frozen.
    let frozen: CGImage?
}

final class CapturePanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    /// Sees scroll events before the content does. Returning true swallows the event.
    var onScroll: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, onScroll?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

extension NSPanel {
    /// On every Space, for controls that follow a recording or stay pinned.
    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    static let activeSpace: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]

    /// The transparent, borderless setup shared by the floating panels.
    func configureOverlay(title: String, level: NSWindow.Level = .floating,
                          behavior: NSWindow.CollectionBehavior = NSPanel.activeSpace, shadow: Bool = false) {
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        self.level = level
        collectionBehavior = behavior
    }
}

extension CapturePanel {
    /// A borderless panel that never activates the app, set up as an overlay.
    static func overlay(_ frame: CGRect, title: String, level: NSWindow.Level = .floating,
                        behavior: NSWindow.CollectionBehavior = NSPanel.activeSpace, shadow: Bool = false) -> CapturePanel {
        let panel = CapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        panel.configureOverlay(title: title, level: level, behavior: behavior, shadow: shadow)
        return panel
    }
}

@MainActor
final class Selection {
    private var panels: [CapturePanel] = []
    private var views: [SelectionView] = []
    private var mode: SelectionMode
    let options: SelectionOptions
    var windows: [SCWindow] = [] {
        didSet { views.forEach { $0.needsDisplay = true } }
    }
    var loadingWindows = true
    var onFinish: ((SelectionResult?) -> Void)?

    // MARK: Confirmation

    /// Recordings and scrolling captures stop on the chosen area so options can be set before starting.
    private var needsConfirmation: Bool { options.purpose == .recording || options.purpose == .scrolling }
    private(set) var confirmed: SelectionResult?
    /// The confirmed area in screen coordinates.
    private(set) var confirmedFrame: CGRect = .zero
    /// Called when an area is confirmed or adjusted, and with nil when the confirmation is withdrawn.
    var onConfirm: ((SelectionResult?) -> Void)?
    /// Return while an area is confirmed, with the modifier keys held, which pick what to record.
    var onSubmit: ((NSEvent.ModifierFlags) -> Void)?

    /// Finishes right away, or holds the area for confirmation. `rect` is in the view's coordinates.
    func propose(_ result: SelectionResult, rect: CGRect) {
        guard needsConfirmation else {
            complete(result)
            return
        }
        confirmed = result
        confirmedFrame = CGRect(x: result.screen.frame.minX + rect.minX, y: result.screen.frame.maxY - rect.maxY,
                                width: rect.width, height: rect.height)
        for view in views {
            view.confirmed = view.screen == result.screen ? (rect, result.area == nil) : nil
        }
        onConfirm?(result)
    }

    func withdraw() {
        guard confirmed != nil else { return }
        confirmed = nil
        for view in views { view.confirmed = nil }
        onConfirm?(nil)
    }

    func submit(modifiers: NSEvent.ModifierFlags) {
        guard confirmed != nil else { return }
        onSubmit?(modifiers)
    }

    /// Resizes the confirmed area around its center, from the size wells.
    func resizeConfirmed(to size: CGSize) {
        guard let confirmed, let area = confirmed.area,
              let view = views.first(where: { $0.screen == confirmed.screen }) else { return }
        let width = min(max(size.width, 20), view.bounds.width), height = min(max(size.height, 20), view.bounds.height)
        let rect = Selection.fixedRect(CGSize(width: width, height: height), at: CGPoint(x: area.midX, y: area.midY), in: view.bounds)
        view.proposeArea(rect)
    }

    func confirmWholeScreen() {
        let screen = confirmed?.screen ?? NSScreen.atPointer
        guard let view = views.first(where: { $0.screen == screen }) ?? views.first else { return }
        view.proposeArea(view.bounds)
    }

    init(mode: SelectionMode, options: SelectionOptions) {
        self.mode = mode
        self.options = options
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
            let view = SelectionView(screen: screen, displayID: id, mode: mode, options: options)
            view.selection = self
            panel.contentView = view
            panel.onKey = { [weak self] event in self?.key(event) ?? false }
            views.append(view)
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(NSEvent.mouseLocation) {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
        }
        if options.freeze || options.magnifier {
            Task { await loadSnapshots() }
        }
        return !panels.isEmpty
    }

    private func key(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_Escape:
            complete(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard confirmed != nil else { return false }
            submit(modifiers: event.modifierFlags)
        case kVK_Space:
            guard !event.isARepeat else { return true }
            withdraw()
            if let activeDrag = views.first(where: { $0.isDragging }) {
                activeDrag.beginMoving()
            } else if options.purpose != .ocr && options.purpose != .scrolling {
                setMode(mode == .area ? .window : .area)
            }
        case kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow:
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGVector = switch Int(event.keyCode) {
            case kVK_LeftArrow: CGVector(dx: -step, dy: 0)
            case kVK_RightArrow: CGVector(dx: step, dy: 0)
            case kVK_DownArrow: CGVector(dx: 0, dy: -step)
            default: CGVector(dx: 0, dy: step)
            }
            if let confirmed, confirmed.area != nil, let view = views.first(where: { $0.screen == confirmed.screen }) {
                view.nudgeConfirmed(by: CGVector(dx: delta.dx, dy: -delta.dy))
            } else {
                nudgePointer(by: delta)
            }
        default:
            return false
        }
        return true
    }

    /// Arrow keys move the pointer a point at a time (10 with Shift) for pixel-exact selections.
    private func nudgePointer(by delta: CGVector) {
        let location = NSEvent.mouseLocation
        let target = CGPoint(x: location.x + delta.dx, y: location.y + delta.dy)
        guard let primary = NSScreen.screens.first, NSScreen.screens.contains(where: { $0.frame.contains(target) }) else { return }
        CGWarpMouseCursorPosition(CGPoint(x: target.x, y: primary.frame.maxY - target.y))
        CGAssociateMouseAndMouseCursorPosition(1)
        for view in views { view.pointerMoved(to: target) }
    }

    private func loadSnapshots() async {
        for view in views {
            guard let (filter, config) = try? await ScreenCapture.configuration(for: .display(view.displayID, nil)),
                  let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { continue }
            view.snapshot = image
        }
    }

    private func setMode(_ mode: SelectionMode) {
        self.mode = mode
        for view in views {
            view.mode = mode
            view.window?.invalidateCursorRects(for: view)
            view.needsDisplay = true
        }
    }

    func complete(_ result: SelectionResult?) {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        let finish = onFinish
        onFinish = nil
        finish?(result)
    }

    func window(at point: CGPoint, display: CGDirectDisplayID) -> SCWindow? {
        let frame = CGDisplayBounds(display)
        let global = CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        return windows.first { $0.frame.contains(global) }
    }

    /// The rectangle an area drag produces. `aspect` is width over height.
    static func dragRect(from start: CGPoint, to end: CGPoint, aspect: CGFloat?, fromCenter: Bool, in bounds: CGRect) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        if let aspect, aspect > 0 {
            let width = abs(dx), height = abs(dy)
            if width / max(height, 0.0001) > aspect {
                dx = (dx < 0 ? -1 : 1) * height * aspect
            } else {
                dy = (dy < 0 ? -1 : 1) * width / aspect
            }
        }
        let rect = fromCenter
            ? CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
            : CGRect(from: start, to: CGPoint(x: start.x + dx, y: start.y + dy))
        return rect.integral.intersection(bounds)
    }

    /// A fixed-size rectangle centered on the pointer, kept on screen.
    static func fixedRect(_ size: CGSize, at point: CGPoint, in bounds: CGRect) -> CGRect {
        let width = min(size.width, bounds.width), height = min(size.height, bounds.height)
        let x = min(max(point.x - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(max(point.y - height / 2, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height).integral
    }
}

@MainActor
final class SelectionView: NSView {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    private let options: SelectionOptions
    weak var selection: Selection?
    var mode: SelectionMode
    /// The display as it looked when the selection opened. Feeds the magnifier and the frozen screen.
    var snapshot: CGImage? {
        didSet { needsDisplay = true }
    }
    private var start: CGPoint?
    private var dragRect: CGRect = .zero
    private var initialMove: (point: CGPoint, rect: CGRect)?
    private var lockedAspect: CGFloat?
    private var cursor: CGPoint = .zero
    private var tracking: NSTrackingArea?
    private var showsHint = true

    init(screen: NSScreen, displayID: CGDirectDisplayID, mode: SelectionMode, options: SelectionOptions) {
        self.screen = screen
        self.displayID = displayID
        self.mode = mode
        self.options = options
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isDragging: Bool { start != nil }

    // MARK: Confirmed area

    /// The held area while recording options are open. Windows can't be adjusted.
    var confirmed: (rect: CGRect, isWindow: Bool)? {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    private var adjust: (edges: RectEdges, start: CGPoint, rect: CGRect)?

    func proposeArea(_ rect: CGRect) {
        selection?.propose(SelectionResult(source: .display(displayID, rect), screen: screen, copy: false, area: rect, frozen: nil),
                           rect: rect)
    }

    func nudgeConfirmed(by delta: CGVector) {
        guard let confirmed, !confirmed.isWindow else { return }
        var rect = confirmed.rect.offsetBy(dx: delta.dx, dy: delta.dy)
        rect.origin.x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        proposeArea(rect)
    }

    private func adjusted(to point: CGPoint) -> CGRect? {
        guard let adjust else { return nil }
        let delta = CGVector(dx: point.x - adjust.start.x, dy: point.y - adjust.start.y)
        let rect = adjust.edges.apply(delta, to: adjust.rect, within: bounds)
        if adjust.edges == .all { return rect }
        let resized = rect.integral.intersection(bounds)
        return resized.width >= 20 && resized.height >= 20 ? resized : nil
    }

    private func drawHandles(around rect: CGRect) {
        let points = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        for point in points {
            let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.35).setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .area ? .crosshair : .pointingHand)
        if let confirmed, !confirmed.isWindow {
            addCursorRect(confirmed.rect.insetBy(dx: 8, dy: 8), cursor: .openHand)
        }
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

    /// Pointer position in this view, from a screen-coordinate location.
    private func local(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x - screen.frame.minX, y: screen.frame.maxY - location.y)
    }

    func pointerMoved(to location: CGPoint) {
        needsDisplay = true
        guard screen.frame.contains(location), start != nil else { return }
        cursor = local(location)
        updateDrag(NSEvent.modifierFlags)
    }

    private var fixedSize: CGSize? {
        if case let .fixed(size) = options.constraint { size } else { nil }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        cursor = convert(event.locationInWindow, from: nil)
        let copy = event.modifierFlags.contains(.control)
        if let confirmed {
            if !confirmed.isWindow, let edges = RectEdges.hit(cursor, in: confirmed.rect, grab: 8) {
                adjust = (edges, cursor, confirmed.rect)
                return
            }
            if confirmed.rect.contains(cursor) { return }
            selection?.withdraw()
        }
        if mode == .window {
            if let candidate = selection?.window(at: cursor, display: displayID) {
                let display = CGDisplayBounds(displayID)
                let rect = candidate.frame.offsetBy(dx: -display.minX, dy: -display.minY).intersection(bounds)
                selection?.propose(SelectionResult(source: .window(candidate), screen: screen, copy: copy, area: nil, frozen: nil),
                                   rect: rect)
            }
            return
        }
        if let fixedSize {
            finish(Selection.fixedRect(fixedSize, at: cursor, in: bounds), copy: copy)
            return
        }
        start = cursor
        dragRect = .zero
        lockedAspect = nil
        showsHint = false
        needsDisplay = true
    }

    func beginMoving() {
        guard initialMove == nil, !dragRect.isEmpty else { return }
        initialMove = (cursor, dragRect)
    }

    override func keyUp(with event: NSEvent) {
        guard Int(event.keyCode) == kVK_Space, initialMove != nil else {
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

    override func flagsChanged(with event: NSEvent) {
        guard start != nil else { return }
        // Shift locks the shape the drag has right now.
        if event.modifierFlags.contains(.shift) {
            if lockedAspect == nil {
                lockedAspect = dragRect.width > 1 && dragRect.height > 1 ? dragRect.width / dragRect.height : 1
            }
        } else {
            lockedAspect = nil
        }
        updateDrag(event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        if adjust != nil {
            if let rect = adjusted(to: convert(event.locationInWindow, from: nil)) { proposeArea(rect) }
            return
        }
        guard start != nil else { return }
        cursor = convert(event.locationInWindow, from: nil)
        updateDrag(event.modifierFlags)
    }

    private func updateDrag(_ flags: NSEvent.ModifierFlags) {
        guard let start else { return }
        if let moving = initialMove {
            let x = moving.rect.minX + cursor.x - moving.point.x
            let y = moving.rect.minY + cursor.y - moving.point.y
            dragRect.origin = CGPoint(
                x: min(max(x, bounds.minX), bounds.maxX - dragRect.width),
                y: min(max(y, bounds.minY), bounds.maxY - dragRect.height)
            )
        } else {
            let ratio: CGFloat? = if case let .ratio(value) = options.constraint { value } else { lockedAspect }
            dragRect = Selection.dragRect(from: start, to: cursor, aspect: ratio, fromCenter: flags.contains(.option), in: bounds)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if adjust != nil {
            adjust = nil
            return
        }
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        initialMove = nil
        lockedAspect = nil
        let copy = event.modifierFlags.contains(.control)
        guard !dragRect.isNull, dragRect.width >= 2, dragRect.height >= 2 else {
            dragRect = .zero
            // A plain click records the whole screen, like CleanShot.
            if options.purpose == .recording {
                finish(bounds, copy: false)
                return
            }
            showsHint = true
            needsDisplay = true
            return
        }
        finish(dragRect.integral.intersection(bounds), copy: copy)
    }

    private func finish(_ rect: CGRect, copy: Bool) {
        var frozen: CGImage?
        if options.freeze, let snapshot {
            let scale = CGFloat(snapshot.width) / bounds.width
            frozen = snapshot.cropping(to: CGRect(x: rect.minX * scale, y: rect.minY * scale,
                                                  width: rect.width * scale, height: rect.height * scale).integral)
        }
        selection?.propose(SelectionResult(source: .display(displayID, rect), screen: screen, copy: copy,
                                           area: rect, frozen: frozen), rect: rect)
    }

    override func rightMouseDown(with event: NSEvent) { selection?.complete(nil) }

    #if DEBUG
    /// Fixed pointer for demo screenshots.
    var demoPointer: CGPoint?
    #endif

    override func draw(_ dirtyRect: NSRect) {
        let pointerLocation = NSEvent.mouseLocation
        var pointerHere = screen.frame.contains(pointerLocation)
        var pointer = local(pointerLocation)
        #if DEBUG
        if let demoPointer { pointer = demoPointer; pointerHere = true }
        #endif

        if options.freeze, let snapshot {
            NSImage(cgImage: snapshot, size: bounds.size).draw(in: bounds, from: .zero, operation: .copy, fraction: 1,
                                                               respectFlipped: true, hints: nil)
        }

        var rect: CGRect = .zero
        if let confirmed {
            rect = confirmed.rect
        } else if mode == .window {
            if pointerHere, let window = selection?.window(at: pointer, display: displayID) {
                let display = CGDisplayBounds(displayID)
                rect = window.frame.offsetBy(dx: -display.minX, dy: -display.minY).intersection(bounds)
            }
        } else if start != nil {
            rect = dragRect
        } else if let fixedSize, pointerHere {
            rect = Selection.fixedRect(fixedSize, at: pointer, in: bounds)
        }

        let shade = NSBezierPath(rect: bounds)
        if !rect.isEmpty { shade.appendRect(rect) }
        shade.windingRule = .evenOdd
        // Keep the cutout hit-testable as the pointer crosses the selected region.
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
        NSColor.black.withAlphaComponent(0.27).setFill()
        shade.fill()

        if mode == .area, start == nil, fixedSize == nil, confirmed == nil, pointerHere {
            drawCrosshair(at: pointer)
        }

        if !rect.isEmpty {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.stroke()
            if let confirmed {
                if !confirmed.isWindow { drawHandles(around: rect) }
            } else if mode == .area {
                let scale = screen.backingScaleFactor
                let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded()))"
                let text = switch options.purpose {
                case .recording: "Release to record  •  \(size)"
                case .ocr: "Release to copy text  •  \(size)"
                case .scrolling: "Release to select  •  \(size)"
                case .screenshot: size
                }
                drawBadge(text, center: rect.midX, top: min(rect.maxY + 7, bounds.maxY - 31))
            }
        } else if showsHint, pointerHere, selection?.confirmed == nil {
            drawBadge(hint, center: bounds.midX, top: bounds.maxY - 85)
        }

        if options.magnifier, mode == .area, confirmed == nil, pointerHere, let snapshot {
            drawMagnifier(at: pointer, from: snapshot)
        }
    }

    private var hint: String {
        if mode == .window {
            if selection?.loadingWindows == true { return "Finding windows…" }
            return options.purpose == .recording
                ? "Click a window to record  •  Space for area  •  Esc to cancel"
                : "Click a window to capture  •  Space for area  •  Esc to cancel"
        }
        switch options.purpose {
        case .recording: return "Drag an area to record  •  Click for full screen  •  Space for windows  •  Esc to cancel"
        case .ocr: return "Drag over the text to copy  •  Esc to cancel"
        case .scrolling: return "Drag over the area that scrolls  •  Esc to cancel"
        case .screenshot:
            if fixedSize != nil { return "Click to capture  •  Esc to cancel" }
            return "Drag to capture  •  Space for windows  •  Esc to cancel"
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
        NSColor(white: 0.25, alpha: 0.55).setStroke()
        lines.stroke()

        let scale = screen.backingScaleFactor
        let label = NSAttributedString(string: "\(Int(point.x * scale))\n\(Int(point.y * scale))", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
        ])
        let size = label.size()
        var origin = CGPoint(x: point.x + 8, y: point.y + 6)
        if origin.x + size.width + 10 > bounds.maxX { origin.x = point.x - size.width - 16 }
        if origin.y + size.height + 6 > bounds.maxY { origin.y = point.y - size.height - 12 }
        let plate = CGRect(origin: origin, size: CGSize(width: size.width + 8, height: size.height + 4))
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 4, yRadius: 4).fill()
        label.draw(at: CGPoint(x: origin.x + 4, y: origin.y + 2))
    }

    /// CleanShot's loupe: a rounded square down-right of the pointer with the pixels around it
    /// enlarged, and a grid band marking the pixel under the pointer.
    private func drawMagnifier(at point: CGPoint, from snapshot: CGImage) {
        let cells = 15, zoom: CGFloat = 8
        let side = CGFloat(cells) * zoom
        var frame = CGRect(x: point.x + 22, y: point.y + 36, width: side, height: side)
        if frame.maxX > bounds.maxX - 4 { frame.origin.x = point.x - side - 22 }
        if frame.maxY > bounds.maxY - 4 { frame.origin.y = point.y - side - 22 }
        let shape = NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = CGSize(width: 0, height: -3)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let scale = CGFloat(snapshot.width) / bounds.width
        let center = CGPoint(x: (point.x * scale).rounded(.down), y: (point.y * scale).rounded(.down))
        let half = CGFloat(cells / 2)
        let wanted = CGRect(x: center.x - half, y: center.y - half, width: CGFloat(cells), height: CGFloat(cells))
        let available = wanted.intersection(CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height))
        if !available.isEmpty, let pixels = snapshot.cropping(to: available) {
            let target = CGRect(x: frame.minX + (available.minX - wanted.minX) * zoom,
                                y: frame.minY + (available.minY - wanted.minY) * zoom,
                                width: available.width * zoom, height: available.height * zoom)
            NSGraphicsContext.current?.imageInterpolation = .none
            NSImage(cgImage: pixels, size: available.size).draw(in: target, from: .zero, operation: .copy, fraction: 1,
                                                                respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none])
        }
        // Grid band through the center pixel.
        let middle = CGRect(x: frame.minX + half * zoom, y: frame.minY + half * zoom, width: zoom, height: zoom)
        NSColor(white: 0.45, alpha: 0.55).setFill()
        CGRect(x: frame.minX, y: middle.minY, width: middle.minX - frame.minX, height: zoom).fill()
        CGRect(x: middle.maxX, y: middle.minY, width: frame.maxX - middle.maxX, height: zoom).fill()
        CGRect(x: middle.minX, y: frame.minY, width: zoom, height: middle.minY - frame.minY).fill()
        CGRect(x: middle.minX, y: middle.maxY, width: zoom, height: frame.maxY - middle.maxY).fill()
        NSColor.white.setStroke()
        NSBezierPath(rect: middle.insetBy(dx: -0.5, dy: -0.5)).stroke()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(white: 0.25, alpha: 0.9).setStroke()
        let border = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
        border.lineWidth = 2
        border.stroke()
    }
}

/// Which edges of a rectangle a drag moves. All four moves the whole rectangle.
struct RectEdges: OptionSet {
    let rawValue: Int
    static let minX = Self(rawValue: 1), maxX = Self(rawValue: 2), minY = Self(rawValue: 4), maxY = Self(rawValue: 8)
    static let all: Self = [.minX, .maxX, .minY, .maxY]

    /// The edges within `grab` of `point`, `.all` further inside the rectangle, or nil outside it.
    static func hit(_ point: CGPoint, in rect: CGRect, grab: CGFloat) -> RectEdges? {
        guard rect.insetBy(dx: -grab, dy: -grab).contains(point) else { return nil }
        var edges: RectEdges = []
        if abs(point.x - rect.minX) <= grab { edges.insert(.minX) }
        if abs(point.x - rect.maxX) <= grab { edges.insert(.maxX) }
        if abs(point.y - rect.minY) <= grab { edges.insert(.minY) }
        if abs(point.y - rect.maxY) <= grab { edges.insert(.maxY) }
        return edges.isEmpty ? .all : edges
    }

    /// `rect` with these edges dragged by `delta`. Moving all four keeps the size and stays inside `bounds`.
    func apply(_ delta: CGVector, to rect: CGRect, within bounds: CGRect) -> CGRect {
        if self == .all {
            var moved = rect
            moved.origin.x = min(max(rect.minX + delta.dx, bounds.minX), bounds.maxX - rect.width)
            moved.origin.y = min(max(rect.minY + delta.dy, bounds.minY), bounds.maxY - rect.height)
            return moved
        }
        let low = CGPoint(x: rect.minX + (contains(.minX) ? delta.dx : 0), y: rect.minY + (contains(.minY) ? delta.dy : 0))
        let high = CGPoint(x: rect.maxX + (contains(.maxX) ? delta.dx : 0), y: rect.maxY + (contains(.maxY) ? delta.dy : 0))
        return CGRect(from: low, to: high)
    }
}
