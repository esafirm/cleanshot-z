import AppKit
import Combine
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

enum AnnotationTool: String, CaseIterable, Identifiable {
    case crop, arrow, rectangle, filledRectangle, ellipse, line, pen, highlighter, text, counter, pixelate

    var id: Self { self }

    var title: String {
        switch self {
        case .crop: "Crop"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .filledRectangle: "Filled Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .counter: "Counter"
        case .pixelate: "Pixelate"
        }
    }

    var symbol: String {
        switch self {
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .pixelate: "checkerboard.rectangle"
        }
    }

    /// Single-key shortcut while the canvas has focus.
    var key: Character {
        switch self {
        case .crop: "c"
        case .arrow: "a"
        case .rectangle: "r"
        case .filledRectangle: "f"
        case .ellipse: "o"
        case .line: "l"
        case .pen: "p"
        case .highlighter: "h"
        case .text: "t"
        case .counter: "n"
        case .pixelate: "x"
        }
    }
}

struct Annotation: Identifiable, Equatable {
    enum Shape: Equatable {
        case arrow(CGPoint, CGPoint)
        case line(CGPoint, CGPoint)
        case rectangle(CGRect, filled: Bool)
        case ellipse(CGRect)
        case pixelate(CGRect)
        case pen([CGPoint])
        case highlighter([CGPoint])
        case text(String, CGPoint)
        case counter(Int, CGPoint)
    }

    var id = UUID()
    var shape: Shape
    var color: NSColor
    /// Stroke width in image pixels. Text and counters scale from it.
    var width: CGFloat

    var fontSize: CGFloat { width * 4.5 }
    var counterRadius: CGFloat { width * 2 + 10 }

    var textAttributes: [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = width * 0.6
        return [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: color, .shadow: shadow]
    }

    var bounds: CGRect {
        switch shape {
        case let .arrow(a, b), let .line(a, b): CGRect(from: a, to: b)
        case let .rectangle(rect, _), let .ellipse(rect), let .pixelate(rect): rect
        case let .pen(points), let .highlighter(points): CGRect(points: points)
        case let .text(string, origin):
            CGRect(origin: origin, size: NSAttributedString(string: string, attributes: textAttributes).size())
        case let .counter(_, center):
            CGRect(x: center.x - counterRadius, y: center.y - counterRadius, width: counterRadius * 2, height: counterRadius * 2)
        }
    }

    /// Hit-tests outlines rather than bounding boxes, so drawing inside an empty shape still works.
    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let reach = tolerance + width / 2
        switch shape {
        case let .arrow(a, b), let .line(a, b):
            return point.distance(toSegment: a, b) <= reach
        case let .rectangle(rect, filled):
            if filled { return rect.insetBy(dx: -reach, dy: -reach).contains(point) }
            return rect.insetBy(dx: -reach, dy: -reach).contains(point) && !rect.insetBy(dx: reach, dy: reach).contains(point)
        case let .ellipse(rect):
            guard rect.width > 0, rect.height > 0 else { return false }
            let dx = (point.x - rect.midX) / (rect.width / 2), dy = (point.y - rect.midY) / (rect.height / 2)
            let distance = sqrt(dx * dx + dy * dy)
            return abs(distance - 1) * min(rect.width, rect.height) / 2 <= reach
        case let .pen(points), let .highlighter(points):
            let reach = if case .highlighter = shape { reach + width * 1.5 } else { reach }
            return zip(points, points.dropFirst()).contains { point.distance(toSegment: $0, $1) <= reach }
                || points.contains { hypot($0.x - point.x, $0.y - point.y) <= reach }
        case .pixelate, .text, .counter:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    mutating func move(by d: CGVector) {
        func m(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + d.dx, y: p.y + d.dy) }
        switch shape {
        case let .arrow(a, b): shape = .arrow(m(a), m(b))
        case let .line(a, b): shape = .line(m(a), m(b))
        case let .rectangle(rect, filled): shape = .rectangle(rect.offsetBy(dx: d.dx, dy: d.dy), filled: filled)
        case let .ellipse(rect): shape = .ellipse(rect.offsetBy(dx: d.dx, dy: d.dy))
        case let .pixelate(rect): shape = .pixelate(rect.offsetBy(dx: d.dx, dy: d.dy))
        case let .pen(points): shape = .pen(points.map(m))
        case let .highlighter(points): shape = .highlighter(points.map(m))
        case let .text(string, origin): shape = .text(string, m(origin))
        case let .counter(number, center): shape = .counter(number, m(center))
        }
    }
}

extension CGRect {
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    init(points: [CGPoint]) {
        guard let first = points.first else { self = .zero; return }
        self = points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

extension CGPoint {
    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(x - a.x, y - a.y) }
        let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / lengthSquared))
        return hypot(x - (a.x + t * dx), y - (a.y + t * dy))
    }
}

// MARK: - Document

@MainActor
final class AnnotationDocument: ObservableObject {
    static let palette: [NSColor] = [
        NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1),
        NSColor(srgbRed: 1, green: 0.58, blue: 0, alpha: 1),
        NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1),
        NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1),
        NSColor(srgbRed: 0.19, green: 0.78, blue: 0.75, alpha: 1),
        NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.6, green: 0.35, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 1, green: 0.18, blue: 0.47, alpha: 1),
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
    ]
    static let widths: [CGFloat] = [3, 6, 10]

    let image: CGImage
    var size: CGSize { CGSize(width: image.width, height: image.height) }
    private(set) lazy var pixelated: CGImage? = Self.pixelate(image)

    @Published private(set) var annotations: [Annotation] = []
    @Published var tool: AnnotationTool = .arrow {
        didSet {
            guard tool != oldValue else { return }
            if tool == .crop {
                selection = nil
                cropDraft = outputRect
            } else if oldValue == .crop {
                applyCrop()
            }
        }
    }
    @Published private(set) var color = palette[0]
    @Published private(set) var widthIndex = 1
    @Published var selection: UUID?
    /// Applied crop in image pixels. Marks keep full-image coordinates, so a crop can be undone or widened.
    @Published private(set) var crop: CGRect?
    /// The crop being edited while the Crop tool is active.
    @Published var cropDraft: CGRect?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private struct Snapshot {
        var annotations: [Annotation]
        var crop: CGRect?
    }

    private var undoStack: [Snapshot] = [] { didSet { canUndo = !undoStack.isEmpty } }
    private var redoStack: [Snapshot] = [] { didSet { canRedo = !redoStack.isEmpty } }
    private var snapshot: Snapshot { Snapshot(annotations: annotations, crop: crop) }

    /// Export compression, set from the bottom bar. Off keeps a lossless PNG.
    @Published var compresses = false
    @Published var reduction: Double

    init(image: CGImage, reduction: Double = 0.5) {
        self.image = image
        self.reduction = reduction
    }

    /// What Copy, Save and drag hand out: the rendered PNG, or a JPEG when compression is on.
    func export() -> CaptureResult? {
        guard let png = render() else { return nil }
        if compresses, let jpeg = try? Compressor.compressImage(png, reduction: reduction) {
            return try? CaptureResult(data: jpeg, type: .jpeg, filename: captureFilename("Screenshot", extension: "jpg"))
        }
        return try? CaptureResult(png: png)
    }

    var fullRect: CGRect { CGRect(origin: .zero, size: size) }
    /// The part of the image that gets exported.
    var outputRect: CGRect { crop ?? fullRect }

    /// Commits the crop draft. Switching away from the Crop tool does this too.
    func applyCrop() {
        guard let draft = cropDraft else { return }
        cropDraft = nil
        let rect = draft.integral.intersection(fullRect)
        let applied: CGRect? = rect.width < 2 || rect.height < 2 || rect == fullRect ? nil : rect
        guard applied != crop else { return }
        checkpoint()
        crop = applied
    }

    func finishCrop() {
        if tool == .crop { tool = .arrow } else { applyCrop() }
    }

    func cancelCrop() {
        cropDraft = nil
        if tool == .crop { tool = .arrow }
    }

    /// Large captures get proportionally thicker strokes, so marks read the same at any size.
    var width: CGFloat {
        Self.widths[widthIndex] * max(1, max(size.width, size.height) / 1400)
    }

    var nextCounter: Int {
        annotations.reduce(0) { if case let .counter(n, _) = $1.shape { max($0, n) } else { $0 } } + 1
    }

    var selected: Annotation? { annotations.first { $0.id == selection } }

    func checkpoint() {
        undoStack.append(snapshot)
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    private func restore(_ state: Snapshot) {
        annotations = state.annotations
        crop = state.crop
        selection = nil
        if cropDraft != nil { cropDraft = outputRect }
    }

    func add(_ annotation: Annotation) {
        checkpoint()
        annotations.append(annotation)
    }

    /// Replaces an annotation without a checkpoint, for live dragging after one was taken.
    func update(_ annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        annotations[index] = annotation
    }

    func remove(_ id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
        if selection == id { selection = nil }
    }

    func deleteSelection() {
        if let selection { remove(selection) }
    }

    func setColor(_ color: NSColor) {
        self.color = color
        restyleSelection { $0.color = color }
    }

    func setWidthIndex(_ index: Int) {
        widthIndex = index
        let width = self.width
        restyleSelection { $0.width = width }
    }

    private func restyleSelection(_ change: (inout Annotation) -> Void) {
        guard var annotation = selected else { return }
        checkpoint()
        change(&annotation)
        update(annotation)
    }

    func topAnnotation(at point: CGPoint, tolerance: CGFloat) -> Annotation? {
        annotations.last { $0.contains(point, tolerance: tolerance) }
    }

    /// Draws the capture and its annotations in a context whose origin is the image's top-left corner.
    func draw(in context: CGContext, including draft: Annotation? = nil, excluding hidden: UUID? = nil) {
        drawImage(image, in: CGRect(origin: .zero, size: size), context: context)
        for annotation in annotations where annotation.id != hidden {
            draw(annotation, in: context)
        }
        if let draft { draw(draft, in: context) }
    }

    func render() -> Data? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let area = outputRect
        guard let context = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: area.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -area.minX, y: -area.minY)
        draw(in: context)
        guard let output = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func draw(_ annotation: Annotation, in context: CGContext) {
        let width = annotation.width
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        context.setStrokeColor(annotation.color.cgColor)
        context.setFillColor(annotation.color.cgColor)
        let shadow = { context.setShadow(offset: .zero, blur: width * 1.2, color: NSColor.black.withAlphaComponent(0.3).cgColor) }

        switch annotation.shape {
        case let .arrow(start, end):
            shadow()
            context.addPath(Self.arrowPath(from: start, to: end, width: width))
            context.fillPath()
        case let .line(a, b):
            shadow()
            context.strokeLineSegments(between: [a, b])
        case let .rectangle(rect, filled):
            shadow()
            let path = CGPath(roundedRect: rect, cornerWidth: width * 0.6, cornerHeight: width * 0.6, transform: nil)
            context.addPath(path)
            if filled { context.fillPath() } else { context.strokePath() }
        case let .ellipse(rect):
            shadow()
            context.strokeEllipse(in: rect)
        case let .pen(points):
            shadow()
            context.addLines(between: points)
            context.strokePath()
        case let .highlighter(points):
            context.setBlendMode(.multiply)
            context.setLineWidth(width * 4)
            context.setLineCap(.square)
            context.setStrokeColor(annotation.color.withAlphaComponent(0.6).cgColor)
            context.addLines(between: points)
            context.strokePath()
        case let .pixelate(rect):
            guard let pixelated else { break }
            context.clip(to: rect)
            drawImage(pixelated, in: CGRect(origin: .zero, size: size), context: context)
        case let .text(string, origin):
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSAttributedString(string: string, attributes: annotation.textAttributes).draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
        case let .counter(number, center):
            let r = annotation.counterRadius
            shadow()
            context.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.setShadow(offset: .zero, blur: 0)
            let label = NSAttributedString(string: "\(number)", attributes: [
                .font: NSFont.systemFont(ofSize: r * 1.15, weight: .bold),
                .foregroundColor: annotation.color.isLight ? NSColor.black : NSColor.white,
            ])
            let labelSize = label.size()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            label.draw(at: CGPoint(x: center.x - labelSize.width / 2, y: center.y - labelSize.height / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A shaft that tapers toward the tail, ending in a solid head.
    static func arrowPath(from start: CGPoint, to end: CGPoint, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return path }
        let head = min(max(width * 4.5, 18), length * 0.9)
        let u = CGPoint(x: dx / length, y: dy / length)
        let n = CGPoint(x: -u.y, y: u.x)
        func p(_ origin: CGPoint, _ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + u.x * along + n.x * across, y: origin.y + u.y * along + n.y * across)
        }
        let neck = -head * 0.75
        path.addLines(between: [
            p(start, 0, width * 0.3), p(end, neck, width * 0.75), p(end, -head, head * 0.55), end,
            p(end, -head, -head * 0.55), p(end, neck, -width * 0.75), p(start, 0, -width * 0.3),
        ])
        path.closeSubpath()
        return path
    }

    static func pixelate(_ image: CGImage) -> CGImage? {
        let source = CIImage(cgImage: image)
        let scale = max(10, CGFloat(image.width) / 70)
        let output = source.clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: scale, kCIInputCenterKey: CIVector(x: 0, y: 0)])
            .cropped(to: source.extent)
        return CIContext().createCGImage(output, from: source.extent)
    }
}

/// Draws a CGImage right side up in a top-left-origin context.
private func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
}

private extension NSColor {
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent > 0.7
    }
}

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

    /// Which crop edges a drag changes. All four means the whole crop moves.
    private struct CropEdges: OptionSet {
        let rawValue: Int
        static let left = Self(rawValue: 1), right = Self(rawValue: 2), top = Self(rawValue: 4), bottom = Self(rawValue: 8)
        static let all: Self = [.left, .right, .top, .bottom]
    }

    private var cropDrag: (edges: CropEdges, start: CGPoint, rect: CGRect)?
    private var isCropping: Bool { document.cropDraft != nil }

    /// The part of the image on screen: everything while cropping, otherwise just the cropped area.
    private var visible: CGRect { isCropping ? document.fullRect : document.outputRect }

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

    private func cropEdges(at viewPoint: CGPoint, in crop: CGRect) -> CropEdges? {
        let frame = toView(crop), grab: CGFloat = 10
        guard frame.insetBy(dx: -grab, dy: -grab).contains(viewPoint) else { return nil }
        var edges: CropEdges = []
        if abs(viewPoint.x - frame.minX) <= grab { edges.insert(.left) }
        if abs(viewPoint.x - frame.maxX) <= grab { edges.insert(.right) }
        if abs(viewPoint.y - frame.minY) <= grab { edges.insert(.top) }
        if abs(viewPoint.y - frame.maxY) <= grab { edges.insert(.bottom) }
        return edges.isEmpty ? .all : edges
    }

    private func dragCrop(to point: CGPoint) {
        guard let drag = cropDrag else { return }
        let full = document.fullRect
        let dx = point.x - drag.start.x, dy = point.y - drag.start.y
        var rect = drag.rect
        if drag.edges == .all {
            rect.origin.x = min(max(rect.minX + dx, 0), full.width - rect.width)
            rect.origin.y = min(max(rect.minY + dy, 0), full.height - rect.height)
        } else if drag.edges.isEmpty {
            rect = CGRect(from: drag.start, to: point)
        } else {
            var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
            if drag.edges.contains(.left) { minX += dx }
            if drag.edges.contains(.right) { maxX += dx }
            if drag.edges.contains(.top) { minY += dy }
            if drag.edges.contains(.bottom) { maxY += dy }
            rect = CGRect(from: CGPoint(x: minX, y: minY), to: CGPoint(x: maxX, y: maxY))
        }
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
        document.draw(in: context, including: draft, excluding: editingText?.id)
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
            cropDrag = cropEdges(at: viewPoint, in: crop).map { ($0, point, crop) } ?? ([], clamped, crop)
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
        case .rectangle, .filledRectangle, .ellipse, .pixelate:
            if constrained {
                let side = max(abs(dx), abs(dy))
                end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            }
            let rect = CGRect(from: start, to: end)
            switch document.tool {
            case .ellipse: return .ellipse(rect)
            case .pixelate: return .pixelate(rect)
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
        if isCropping, event.keyCode == 36 || event.keyCode == 76 {
            document.finishCrop()
            return
        }
        if isCropping, event.keyCode == 53 {
            document.cancelCrop()
            return
        }
        switch event.keyCode {
        case 51, 117: document.deleteSelection()
        case 53: document.selection = nil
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

private struct CanvasView: NSViewRepresentable {
    let document: AnnotationDocument

    func makeNSView(context: Context) -> AnnotationCanvas { AnnotationCanvas(document: document) }
    func updateNSView(_ view: AnnotationCanvas, context: Context) {}
}

// MARK: - Window

@MainActor
final class AnnotateWindow: NSObject, NSWindowDelegate {
    enum Outcome {
        case copied, saved
        /// Closed without copying or saving. Carries the edited PNG when anything changed.
        case closed(Data?)
    }

    let document: AnnotationDocument
    private let window: NSWindow
    private let folder: URL
    private var outcome: Outcome?
    var onFinish: ((Outcome) -> Void)?

    init?(result: CaptureResult, folder: URL, reduction: Double) {
        guard let source = CGImageSourceCreateWithData(result.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        document = AnnotationDocument(image: image, reduction: reduction)
        self.folder = folder
        let visible = NSScreen.atPointer?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let backing = NSScreen.atPointer?.backingScaleFactor ?? 2
        let chrome = CGSize(width: 56, height: 52 + 52 + 56)
        let ideal = CGSize(width: document.size.width / backing + chrome.width, height: document.size.height / backing + chrome.height)
        let size = CGSize(width: min(max(ideal.width, 760), visible.width * 0.9),
                          height: min(max(ideal.height, 480), visible.height * 0.9))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Annotate"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 760, height: 420)
        window.delegate = self
        let view = AnnotateView(document: document, copy: { [weak self] in self?.finish(.copied) },
                                save: { [weak self] in self?.finish(.saved) })
        window.contentView = NSHostingView(rootView: view)
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func finish(_ outcome: Outcome) {
        document.applyCrop()
        guard let export = document.export() else {
            fail("The image could not be encoded as PNG.")
            return
        }
        do {
            switch outcome {
            case .copied:
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setData(export.data, forType: export.pasteboardType) else { throw CaptureError.clipboard }
            case .saved:
                try export.data.write(to: folder.appendingPathComponent(export.filename),
                              options: .withoutOverwriting)
            case .closed:
                break
            }
        } catch {
            fail(error.localizedDescription)
            return
        }
        self.outcome = outcome
        window.close()
    }

    private func fail(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t export the image"
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }

    func windowWillClose(_ notification: Notification) {
        document.applyCrop()
        let outcome = outcome ?? .closed(document.annotations.isEmpty && document.crop == nil ? nil : document.render())
        onFinish?(outcome)
        onFinish = nil
    }
}

// MARK: - Window content

private struct AnnotateView: View {
    @ObservedObject var document: AnnotationDocument
    let copy: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .frame(height: 52)
            Divider()
            CanvasView(document: document)
                .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            bottomBar
        }
        .ignoresSafeArea(edges: .top)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(AnnotationTool.allCases) { tool in
                    ToolButton(symbol: tool.symbol, selected: document.tool == tool) {
                        document.tool = tool
                        document.selection = nil
                    }
                    .help("\(tool.title) (\(tool.key.uppercased()))")
                    .accessibilityLabel(tool.title)
                }
            }
            Divider().frame(height: 22)
            ColorWell(document: document)
            WidthPicker(document: document)
            Divider().frame(height: 22)
            HStack(spacing: 2) {
                ToolButton(symbol: "arrow.uturn.backward", selected: false, action: document.undo)
                    .disabled(!document.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                    .help("Undo (⌘Z)")
                    .accessibilityLabel("Undo")
                ToolButton(symbol: "arrow.uturn.forward", selected: false, action: document.redo)
                    .disabled(!document.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .help("Redo (⇧⌘Z)")
                    .accessibilityLabel("Redo")
            }
        }
        .padding(.leading, 70)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        Group {
            if let crop = document.cropDraft {
                cropBar(crop)
            } else {
                exportBar
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private func cropBar(_ crop: CGRect) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: "Crop  \(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Reset") { document.cropDraft = document.fullRect }
                .disabled(crop == document.fullRect)
                .help("Use the whole image")
            HStack(spacing: 8) {
                Button("Cancel", action: document.cancelCrop)
                    .keyboardShortcut(.cancelAction)
                    .help("Keep the previous crop (Esc)")
                Button("Apply", action: document.finishCrop)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .help("Apply the crop (Return)")
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var exportBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 12) {
                Text(verbatim: "\(Int(document.outputRect.width)) × \(Int(document.outputRect.height))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                CompressionControl(enabled: $document.compresses, reduction: $document.reduction,
                                   note: "Exports a JPEG. Transparency is flattened onto white.")
                    .controlSize(.regular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DragHandle(document: document)
                .frame(width: 104, height: 30)
                .help("Drag the annotated image into another app")
            HStack(spacing: 8) {
                Button("Copy", action: copy)
                    .keyboardShortcut("c", modifiers: .command)
                    .help("Copy and close (⌘C)")
                Button("Save", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .help("Save to the capture folder and close (⌘S)")
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct ToolButton: View {
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(isEnabled ? 0.85 : 0.3))
                .frame(width: 32, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.primary.opacity(hovering && isEnabled ? 0.08 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct ColorWell: View {
    @ObservedObject var document: AnnotationDocument
    @State private var showsPalette = false

    var body: some View {
        Button {
            showsPalette.toggle()
        } label: {
            Circle()
                .fill(Color(nsColor: document.color))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.2)) }
                .padding(2)
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5) }
                .frame(width: 24, height: 24)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Color")
        .accessibilityLabel("Color")
        .popover(isPresented: $showsPalette, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 5), spacing: 8) {
                    ForEach(AnnotationDocument.palette, id: \.self) { color in
                        Button {
                            document.setColor(color)
                            showsPalette = false
                        } label: {
                            Circle()
                                .fill(Color(nsColor: color))
                                .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
                                .overlay {
                                    if color == document.color {
                                        Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-4)
                                    }
                                }
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Divider()
                ColorPicker("Custom color", selection: Binding(
                    get: { Color(nsColor: document.color) },
                    set: { document.setColor(NSColor($0)) }
                ))
                .font(.callout)
            }
            .padding(14)
        }
    }
}

private struct WidthPicker: View {
    @ObservedObject var document: AnnotationDocument

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AnnotationDocument.widths.indices, id: \.self) { index in
                let selected = document.widthIndex == index
                Button {
                    document.setWidthIndex(index)
                } label: {
                    Circle()
                        .fill(selected ? Color.white : Color.primary.opacity(0.75))
                        .frame(width: CGFloat(4 + index * 3), height: CGFloat(4 + index * 3))
                        .frame(width: 26, height: 30)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(["Thin", "Medium", "Thick"][index])
                .accessibilityLabel(["Thin", "Medium", "Thick"][index] + " stroke")
            }
        }
    }
}

private struct DragHandle: NSViewRepresentable {
    let document: AnnotationDocument

    func makeNSView(context: Context) -> DragHandleView { DragHandleView(document: document) }
    func updateNSView(_ view: DragHandleView, context: Context) {}
}

final class DragHandleView: NSView, NSDraggingSource {
    private let document: AnnotationDocument

    init(document: AnnotationDocument) {
        self.document = document
        super.init(frame: .zero)
        toolTip = "Drag the annotated image into another app"
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.stroke()
        let label = NSAttributedString(string: "✋ Drag me", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let export = MainActor.assumeIsolated({ document.export() }) else { return }
        let image = export.image
        let exporter = ScreenshotPromise(data: export.data, filename: export.filename)
        let provider = NSFilePromiseProvider(fileType: export.type.identifier, delegate: exporter)
        provider.userInfo = exporter
        let item = NSDraggingItem(pasteboardWriter: provider)
        let aspect = image.size.height / max(image.size.width, 1)
        item.setDraggingFrame(CGRect(x: 0, y: 0, width: 160, height: 160 * aspect), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
