import AppKit
import Carbon
import Combine
import SwiftUI

// MARK: - Canvas

@MainActor
final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    let document: AnnotationDocument
    private var changes: AnyCancellable?
    private var draft: Annotation?
    private var dragStart: CGPoint?
    private var moving: (original: Annotation, start: CGPoint, checkpointed: Bool)?
    private var textField: NSTextField?
    private var textOrigin: CGPoint?
    private var editingText: Annotation?

    init(document: AnnotationDocument) {
        self.document = document
        super.init(frame: .zero)
        changes = document.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.needsDisplay = true
                self?.window?.invalidateCursorRects(for: self!)
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var cropDrag: (edges: RectEdges, start: CGPoint, rect: CGRect)?
    private var isCropping: Bool { document.cropDraft != nil }

    /// The part of the image on screen: everything while cropping, otherwise just the cropped area.
    private var visible: CGRect { isCropping ? document.fullRect : document.backgroundRect }

    /// Fits the visible image inside the canvas, never larger than its native Retina size.
    private var scale: CGFloat {
        let available = bounds.insetBy(dx: 28, dy: 28).size
        let native = 1 / (window?.backingScaleFactor ?? 2)
        return max(0.01, min(available.width / visible.width, available.height / visible.height, native))
    }

    private var imageRect: CGRect {
        let size = CGSize(width: visible.width * scale, height: visible.height * scale)
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }

    private func toImage(_ point: CGPoint) -> CGPoint {
        CGPoint(x: visible.minX + (point.x - imageRect.minX) / scale, y: visible.minY + (point.y - imageRect.minY) / scale)
    }

    private func toView(_ point: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + (point.x - visible.minX) * scale, y: imageRect.minY + (point.y - visible.minY) * scale)
    }

    private func toView(_ rect: CGRect) -> CGRect {
        CGRect(origin: toView(rect.origin), size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }

    override func resetCursorRects() {
        addCursorRect(imageRect, cursor: document.tool == .text ? .iBeam : .crosshair)
    }

    private func drawCropOverlay(_ crop: CGRect) {
        let frame = toView(crop)
        let shade = NSBezierPath(rect: imageRect)
        shade.appendRect(frame)
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        shade.fill()

        NSColor.white.withAlphaComponent(0.3).setStroke()
        let thirds = NSBezierPath()
        for i in 1...2 {
            let x = frame.minX + frame.width * CGFloat(i) / 3, y = frame.minY + frame.height * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: x, y: frame.minY))
            thirds.line(to: CGPoint(x: x, y: frame.maxY))
            thirds.move(to: CGPoint(x: frame.minX, y: y))
            thirds.line(to: CGPoint(x: frame.maxX, y: y))
        }
        thirds.lineWidth = 1
        thirds.stroke()

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: frame)
        border.lineWidth = 1
        border.stroke()

        // Corner brackets and edge bars mark where to grab.
        let handles = NSBezierPath()
        let arm = min(18, frame.width / 2, frame.height / 2)
        for (x, y, dx, dy) in [(frame.minX, frame.minY, 1.0, 1.0), (frame.maxX, frame.minY, -1.0, 1.0),
                               (frame.minX, frame.maxY, 1.0, -1.0), (frame.maxX, frame.maxY, -1.0, -1.0)] {
            handles.move(to: CGPoint(x: x + dx * arm, y: y))
            handles.line(to: CGPoint(x: x, y: y))
            handles.line(to: CGPoint(x: x, y: y + dy * arm))
        }
        let bar = min(10, frame.width / 4, frame.height / 4)
        for (a, b) in [(CGPoint(x: frame.midX - bar, y: frame.minY), CGPoint(x: frame.midX + bar, y: frame.minY)),
                       (CGPoint(x: frame.midX - bar, y: frame.maxY), CGPoint(x: frame.midX + bar, y: frame.maxY)),
                       (CGPoint(x: frame.minX, y: frame.midY - bar), CGPoint(x: frame.minX, y: frame.midY + bar)),
                       (CGPoint(x: frame.maxX, y: frame.midY - bar), CGPoint(x: frame.maxX, y: frame.midY + bar))] {
            handles.move(to: a)
            handles.line(to: b)
        }
        handles.lineWidth = 4
        handles.lineCapStyle = .round
        handles.lineJoinStyle = .round
        handles.stroke()

        let label = NSAttributedString(string: "\(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
        ])
        let size = label.size()
        var plate = CGRect(x: frame.minX, y: frame.minY - size.height - 14, width: size.width + 14, height: size.height + 6)
        if plate.minY < imageRect.minY { plate.origin.y = frame.minY + 8; plate.origin.x += 8 }
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: plate.minX + 7, y: plate.minY + 3))
    }

    private func dragCrop(to point: CGPoint) {
        guard let drag = cropDrag else { return }
        let full = document.fullRect
        // No edges means a fresh crop drawn from where the drag started.
        let rect = drag.edges.isEmpty ? CGRect(from: drag.start, to: point)
            : drag.edges.apply(CGVector(dx: point.x - drag.start.x, dy: point.y - drag.start.y), to: drag.rect, within: full)
        document.cropDraft = rect.intersection(full)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.fill(rect)
        context.restoreGState()

        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -visible.minX, y: -visible.minY)
        document.draw(in: context, including: draft, excluding: editingText?.id, decorated: !isCropping,
                      display: (scale, window?.backingScaleFactor ?? 2))
        context.restoreGState()

        if let crop = document.cropDraft {
            drawCropOverlay(crop)
        } else if let selected = document.selected {
            let frame = toView(selected.bounds)
                .insetBy(dx: -6 - selected.width * scale / 2, dy: -6 - selected.width * scale / 2)
            let outline = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
            outline.lineWidth = 1.5
            NSColor.white.withAlphaComponent(0.9).setStroke()
            outline.stroke()
            outline.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            outline.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = toImage(viewPoint)
        let tolerance = 6 / scale

        if let crop = document.cropDraft {
            if event.clickCount == 2, crop.contains(point) {
                document.finishCrop()
                return
            }
            // Outside the current crop, a drag draws a new one.
            let clamped = CGPoint(x: min(max(point.x, 0), document.size.width), y: min(max(point.y, 0), document.size.height))
            cropDrag = RectEdges.hit(viewPoint, in: toView(crop), grab: 10).map { ($0, point, crop) } ?? ([], clamped, crop)
            return
        }

        if let hit = document.topAnnotation(at: point, tolerance: tolerance) {
            if event.clickCount == 2, case let .text(string, origin) = hit.shape {
                beginText(at: origin, editing: hit, string: string)
                return
            }
            document.selection = hit.id
            moving = (hit, point, false)
            return
        }
        document.selection = nil

        switch document.tool {
        case .counter:
            document.add(Annotation(shape: .counter(document.nextCounter, point), color: document.color, width: document.width))
        case .text:
            beginText(at: point)
        default:
            dragStart = point
            draft = makeShape(from: point, to: point, constrained: false).map {
                Annotation(shape: $0, color: document.color, width: document.width)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = toImage(convert(event.locationInWindow, from: nil))
        if cropDrag != nil {
            dragCrop(to: point)
            return
        }
        if var state = moving {
            if !state.checkpointed {
                document.checkpoint()
                state.checkpointed = true
                moving = state
            }
            var annotation = state.original
            annotation.move(by: CGVector(dx: point.x - state.start.x, dy: point.y - state.start.y))
            document.update(annotation)
            return
        }
        guard let start = dragStart, var draft else { return }
        switch draft.shape {
        case let .pen(points): draft.shape = .pen(points + [point])
        case let .highlighter(points):
            // Highlighter strokes stay straight, like a marker pulled across text.
            draft.shape = .highlighter([points[0], event.modifierFlags.contains(.shift) ? point : CGPoint(x: point.x, y: points[0].y)])
        default:
            if let shape = makeShape(from: start, to: point, constrained: event.modifierFlags.contains(.shift)) {
                draft.shape = shape
            }
        }
        self.draft = draft
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = cropDrag {
            cropDrag = nil
            // A click without a drag outside the crop keeps the old one.
            if let crop = document.cropDraft, toView(crop).width < 4 || toView(crop).height < 4 {
                document.cropDraft = drag.rect
            }
            return
        }
        moving = nil
        defer {
            draft = nil
            dragStart = nil
            needsDisplay = true
        }
        guard let draft else { return }
        let bounds = draft.bounds
        let isPath = if case .pen = draft.shape { true } else { false }
        guard isPath || max(bounds.width, bounds.height) * scale >= 4 else { return }
        document.add(draft)
    }

    private func makeShape(from start: CGPoint, to end: CGPoint, constrained: Bool) -> Annotation.Shape? {
        var end = end
        let dx = end.x - start.x, dy = end.y - start.y
        switch document.tool {
        case .arrow, .line:
            if constrained {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                let length = hypot(dx, dy)
                end = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            }
            return document.tool == .arrow ? .arrow(start, end) : .line(start, end)
        case .rectangle, .filledRectangle, .ellipse, .pixelate, .blur, .spotlight:
            if constrained {
                let side = max(abs(dx), abs(dy))
                end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            }
            let rect = CGRect(from: start, to: end)
            switch document.tool {
            case .ellipse: return .ellipse(rect)
            case .pixelate: return .pixelate(rect)
            case .blur: return .blur(rect)
            case .spotlight: return .spotlight(rect)
            default: return .rectangle(rect, filled: document.tool == .filledRectangle)
            }
        case .pen: return .pen([start, end])
        case .highlighter: return .highlighter([start, end])
        case .text, .counter, .crop: return nil
        }
    }

    // MARK: Text editing

    private func beginText(at origin: CGPoint, editing existing: Annotation? = nil, string: String = "") {
        let style = existing ?? Annotation(shape: .text("", origin), color: document.color, width: document.width)
        editingText = existing
        textOrigin = origin
        let field = NSTextField(string: string)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: style.fontSize * scale, weight: .bold)
        field.textColor = style.color
        field.delegate = self
        field.placeholderString = "Text"
        addSubview(field)
        textField = field
        layoutTextField()
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func layoutTextField() {
        guard let field = textField, let textOrigin else { return }
        field.sizeToFit()
        let view = toView(textOrigin)
        // NSTextField insets its text by about 2pt.
        field.frame = CGRect(x: view.x - 2, y: view.y, width: max(field.frame.width + 12, 40), height: field.frame.height)
    }

    func controlTextDidChange(_ notification: Notification) { layoutTextField() }

    func controlTextDidEndEditing(_ notification: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            textField?.stringValue = editingText.flatMap { if case let .text(s, _) = $0.shape { s } else { nil } } ?? ""
            commitText()
            return true
        }
        return false
    }

    private func commitText() {
        guard let field = textField, let origin = textOrigin else { return }
        textField = nil
        textOrigin = nil
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        if let existing = editingText {
            editingText = nil
            if string.isEmpty {
                document.remove(existing.id)
            } else if case let .text(old, _) = existing.shape, old != string {
                document.checkpoint()
                var updated = existing
                updated.shape = .text(string, origin)
                document.update(updated)
            }
        } else if !string.isEmpty {
            document.add(Annotation(shape: .text(string, origin), color: document.color, width: document.width))
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if isCropping, Int(event.keyCode) == kVK_Return || Int(event.keyCode) == kVK_ANSI_KeypadEnter {
            document.finishCrop()
            return
        }
        if isCropping, Int(event.keyCode) == kVK_Escape {
            document.cancelCrop()
            return
        }
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete: document.deleteSelection()
        case kVK_Escape: document.selection = nil
        default:
            guard modifiers.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased().first,
                  let tool = AnnotationTool.allCases.first(where: { $0.key == key }) else {
                super.keyDown(with: event)
                return
            }
            document.tool = tool
        }
    }
}

struct CanvasView: NSViewRepresentable {
    let document: AnnotationDocument

    func makeNSView(context: Context) -> AnnotationCanvas { AnnotationCanvas(document: document) }
    func updateNSView(_ view: AnnotationCanvas, context: Context) {}
}
