import AppKit
import ImageIO
import SwiftUI

// MARK: - Window

@MainActor
final class AnnotateWindow: NSObject, NSWindowDelegate {
    enum Outcome {
        case copied
        /// Dragged into another app or Finder, which took it.
        case dropped
        /// Closed by hand. Carries the edited image when anything changed, with its file when that is up to date.
        case closed(CaptureResult?)
    }

    let document: AnnotationDocument
    private let window: NSWindow
    private let folder: URL
    private var outcome: Outcome?
    /// The last save. Saving again updates its file, and closing hands it back unless it was edited since.
    private var saved: CaptureResult?
    var onSave: ((URL) -> Void)?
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
        let size = CGSize(width: min(max(ideal.width, 900), visible.width * 0.9),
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
        window.minSize = CGSize(width: 900, height: 480)
        window.delegate = self
        let view = AnnotateView(document: document, copy: { [weak self] in self?.copy() },
                                save: { [weak self] in self?.save() },
                                dropped: { [weak self] in self?.dropped() })
        window.contentView = NSHostingView(rootView: view)
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func copy() {
        export { image in
            try image.copyToPasteboard()
            outcome = .copied
            window.close()
        }
    }

    /// Saves without closing, so the image can be edited further or copied and dragged as well.
    func save() {
        export { image in
            var image = image
            let url = try image.save(in: folder, replacing: saved)
            image.fileURL = url
            saved = image
            onSave?(url)
        }
    }

    private func export(_ use: (CaptureResult) throws -> Void) {
        document.finishCrop()
        guard let image = document.export() else {
            fail("The image could not be encoded.")
            return
        }
        do {
            try use(image)
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// The image went into another app, so the capture is done with, like after Copy.
    private func dropped() {
        outcome = .dropped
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
        onFinish?(outcome ?? .closed(edited))
        onFinish = nil
    }

    private var edited: CaptureResult? {
        if let saved, document.export()?.data == saved.data { return saved }
        let unchanged = document.annotations.isEmpty && document.crop == nil && document.background == nil
        return unchanged ? nil : document.render().flatMap { try? CaptureResult(png: $0) }
    }
}

// MARK: - Window content

private struct AnnotateView: View {
    @ObservedObject var document: AnnotationDocument
    let copy: () -> Void
    let save: () -> Void
    let dropped: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .frame(height: 52)
            Divider()
            HStack(spacing: 0) {
                CanvasView(document: document)
                    .background(Color(nsColor: .underPageBackgroundColor))
                if document.showsBackgroundPanel {
                    Divider()
                    BackgroundPanel(document: document)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(Motion.snap, value: document.showsBackgroundPanel)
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
            ToolButton(symbol: "photo.on.rectangle.angled", selected: document.showsBackgroundPanel) {
                document.showsBackgroundPanel.toggle()
                if document.showsBackgroundPanel, document.background == nil { document.background = BackgroundStyle() }
            }
            .help("Background")
            .accessibilityLabel("Background")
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
                Text(verbatim: "\(Int(document.backgroundRect.width)) × \(Int(document.backgroundRect.height))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                CompressionControl(enabled: $document.compresses, reduction: $document.reduction,
                                   note: "Exports a JPEG. Transparency is flattened onto white.")
                    .controlSize(.regular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DragHandle(document: document, onDrop: dropped)
                .frame(width: 104, height: 30)
                .help("Drag the annotated image into another app, which closes the editor")
            HStack(spacing: 8) {
                Button("Copy", action: copy)
                    .keyboardShortcut("c", modifiers: .command)
                    .help("Copy and close (⌘C)")
                Button("Save", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .help("Save to the capture folder (⌘S)")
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
    let onDrop: () -> Void

    func makeNSView(context: Context) -> DragHandleView { DragHandleView(document: document) }
    func updateNSView(_ view: DragHandleView, context: Context) { view.onDrop = onDrop }
}

private final class DragHandleView: NSView, NSDraggingSource {
    private let document: AnnotationDocument
    var onDrop: (() -> Void)?

    init(document: AnnotationDocument) {
        self.document = document
        super.init(frame: .zero)
        toolTip = "Drag the annotated image into another app, which closes the editor"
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
        guard let export = MainActor.assumeIsolated({ document.export() }), let url = try? export.temporaryFile() else { return }
        let image = export.image
        let aspect = image.size.height / max(image.size.width, 1)
        let item = fileDragItem(url, image: image, frame: CGRect(x: 0, y: 0, width: 160, height: 160 * aspect))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { onDrop?() }
    }
}
