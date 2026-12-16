import AppKit
import ImageIO
import SwiftUI

// MARK: - Window

@MainActor
final class AnnotateWindow: NSObject, NSWindowDelegate {
    enum Outcome {
        case copied
        case saved(URL)
        /// Dragged into another app or Finder, which took it.
        case dropped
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
        let view = AnnotateView(document: document, copy: { [weak self] in self?.finish(saving: false) },
                                save: { [weak self] in self?.finish(saving: true) },
                                dropped: { [weak self] in self?.dropped() })
        window.contentView = NSHostingView(rootView: view)
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func finish(saving: Bool) {
        document.applyCrop()
        guard let export = document.export() else {
            fail("The image could not be encoded.")
            return
        }
        do {
            if saving {
                outcome = try .saved(export.save(in: folder))
            } else {
                try export.copyToPasteboard()
                outcome = .copied
            }
        } catch {
            fail(error.localizedDescription)
            return
        }
        window.close()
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
        let unchanged = document.annotations.isEmpty && document.crop == nil && document.background == nil
        let outcome = outcome ?? .closed(unchanged ? nil : document.render())
        onFinish?(outcome)
        onFinish = nil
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
