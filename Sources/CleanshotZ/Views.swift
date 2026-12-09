import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private let accent = Color(nsColor: NSColor(name: "CleanshotZAccent") { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.55, green: 0.90, blue: 0.78, alpha: 1)
        : NSColor(srgbRed: 0.13, green: 0.37, blue: 0.30, alpha: 1)
})

struct PickerView: View {
    @ObservedObject var app: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Capture", systemImage: "viewfinder")
                    .font(.headline)
                    .foregroundStyle(accent)
                Spacer()
                Button("Close", systemImage: "xmark", action: app.closePicker)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Close picker (Esc)")
            }
            Picker("Capture type", selection: $app.pickerKind) {
                ForEach(CaptureKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("S for Screenshot, R for Recording")

            if app.pickerKind == .recording, let phase = app.recordingPhase {
                HStack {
                    Label(phase == .stopping ? "Saving recording…" : "Recording in progress",
                          systemImage: "record.circle.fill")
                        .foregroundStyle(phase == .stopping ? Color.secondary : Color.red)
                    Spacer()
                    Button(phase == .starting ? "Cancel" : "Stop Recording", action: app.stopRecording)
                        .disabled(phase == .stopping)
                }
                .frame(height: 66)
            } else {
                captureButtons
            }

            HStack {
                if app.pickerKind == .recording, app.recordingPhase == nil {
                    Toggle("Include system audio", isOn: $app.systemAudio)
                        .toggleStyle(.checkbox)
                }
                Spacer()
                Text("S  Screenshot   R  Recording")
                    .monospaced()
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
        .tint(accent)
    }

    private var captureButtons: some View {
        HStack(spacing: 8) {
            ForEach(Array(Action.captureSources.enumerated()), id: \.element) { index, action in
                let name = action == .fullscreen ? "Display" : action == .window ? "Window" : "Area"
                Button {
                    app.selectCaptureSource(action)
                } label: {
                    VStack(spacing: 7) {
                        HStack(spacing: 0) {
                            Image(systemName: action.symbol)
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(accent)
                            Spacer()
                            Text(String(index + 1)).modifier(KeyHint())
                        }
                        Text(name)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 61)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel((app.pickerKind == .recording ? "Record " : "Capture ") + name)
                .help("Press \(index + 1)")
            }
        }
    }
}

private struct KeyHint: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption2.monospaced().weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

struct SettingsView: View {
    @ObservedObject var app: AppController
    @State private var settingsTab = 0

    var body: some View {
        TabView(selection: $settingsTab) {
            shortcuts
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(0)
            saveAndRecord
                .tabItem { Label("Saving & Recording", systemImage: "folder") }
                .tag(1)
        }
        .padding(14)
        .tint(accent)
        .onChange(of: settingsTab) { app.finishEditing() }
    }

    private var shortcuts: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Keyboard Shortcuts").font(.headline)
                    Spacer()
                    Button("Restore Defaults", action: app.resetShortcuts)
                }
                shortcutSection("Global", actions: Action.globalActions)
                Divider()
                shortcutSection("Quick Preview", actions: Action.previewActions)

                if !app.unavailable.isEmpty {
                    Label("Unavailable shortcuts may be in use by macOS or another app. To use ⌘⇧3, ⌘⇧4, or ⌘⇧5, turn off the matching shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.", systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry Shortcuts", action: app.refreshShortcuts)
                }
            }
            .padding(14)
        }
    }

    private var saveAndRecord: some View {
        Form {
            Section("Saving") {
                LabeledContent("Capture folder") {
                    Text(app.outputFolder.path(percentEncoded: false))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose…", action: app.chooseFolder)
                }
            }
            Section("Recording") {
                Toggle("Include system audio", isOn: $app.systemAudio)
                LabeledContent("Video format", value: "MP4")
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutSection(_ title: String, actions: [Action]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 5)
            ForEach(actions) { action in
                HStack {
                    Label(action.title, systemImage: action.symbol)
                        .labelStyle(.titleAndIcon)
                    Spacer()
                    if app.unavailable.contains(action) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Shortcut unavailable")
                    }
                    Button {
                        app.recordShortcut(action)
                    } label: {
                        Text(app.editingShortcut == action ? "Press keys…" : app.bindings[action]?.glyphs ?? "Set Shortcut")
                            .monospaced()
                            .frame(minWidth: 100)
                    }
                    .accessibilityLabel("Change shortcut for \(action.title)")
                    .accessibilityValue(app.bindings[action]?.glyphs ?? "Unassigned")
                    if app.editingShortcut == action {
                        Button("Cancel shortcut edit", systemImage: "escape", action: app.finishEditing)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Cancel (Esc)")
                    } else {
                        Button("Clear shortcut", systemImage: "xmark.circle") { app.clearShortcut(action) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(app.bindings[action] == nil)
                            .help("Clear shortcut for \(action.title)")
                    }
                }
                .padding(.vertical, 4)
                if app.editingShortcut == action {
                    Text(app.shortcutMessage.isEmpty ? "Press a new shortcut or Esc to cancel." : app.shortcutMessage)
                        .font(.callout)
                        .foregroundStyle(app.shortcutMessage.isEmpty ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                }
            }
        }
    }
}

struct PreviewView: View {
    @ObservedObject var app: AppController

    var body: some View {
        VStack(spacing: 8) {
            header
            switch app.currentItem {
            case let .screenshot(result):
                DragImage(result: result)
                    .frame(maxWidth: .infinity)
                    .frame(height: 130)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel("Screenshot, \(Int(result.size.width)) by \(Int(result.size.height)) pixels")
                HStack {
                    Text("\(Int(result.size.width)) × \(Int(result.size.height))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    previewButton("Copy", action: .copy) {
                        app.usePreview(.copy, keep: NSEvent.modifierFlags.contains(.option))
                    }
                    previewButton("Save", action: .save) { app.usePreview(.save) }
                }
            case let .recording(video):
                videoThumbnail(video)
                HStack {
                    Text(video.durationLabel ?? "MP4").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    previewButton("Finder", action: .save) { app.usePreview(.save) }
                    previewButton("Play", action: .copy) { app.usePreview(.copy) }.disabled(!video.isPlayable)
                }
            case nil:
                EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.14)).allowsHitTesting(false) }
        .tint(accent)
        .contextMenu {
            Button("Remove from Quick Preview", action: app.removeCurrentPreview)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button("Hide Quick Preview", systemImage: "xmark", action: app.hidePreview)
                .labelStyle(.iconOnly)
                .help(app.bindings[.dismiss].map { "Hide Quick Preview (\($0.glyphs))" } ?? "Hide Quick Preview")
            if case .recording = app.currentItem {
                Text("Recording").font(.callout.weight(.semibold))
            } else {
                Text("Screenshot").font(.callout.weight(.semibold))
            }
            Spacer()
            if app.items.count > 1 {
                Button("Previous capture", systemImage: "chevron.left") { app.movePreview(by: -1) }
                    .labelStyle(.iconOnly)
                    .disabled(app.itemIndex == 0)
                Text("\(app.itemIndex + 1) of \(app.items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Next capture", systemImage: "chevron.right") { app.movePreview(by: 1) }
                    .labelStyle(.iconOnly)
                    .disabled(app.itemIndex + 1 == app.items.count)
            }
        }
        .buttonStyle(.borderless)
    }

    private func videoThumbnail(_ video: VideoPreview) -> some View {
        Button {
            app.usePreview(.copy)
        } label: {
            ZStack {
                if let thumbnail = video.thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                }
                if video.isPlayable {
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(.black.opacity(0.7), in: Circle())
                } else {
                    Label("Playback unavailable", systemImage: "exclamationmark.circle")
                        .font(.callout)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 130)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(!video.isPlayable)
        .accessibilityLabel("Play recording")
    }

    private func previewButton(_ title: String, action: Action, handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            HStack(spacing: 4) {
                Text(title).fixedSize()
                if let shortcut = app.bindings[action] {
                    Text(shortcut.glyphs)
                        .modifier(KeyHint())
                        .lineLimit(1)
                        .frame(maxWidth: 49)
                }
            }
        }
        .accessibilityLabel(title)
        .help(app.bindings[action].map { "\(title) (\($0.glyphs))" } ?? title)
    }
}

private struct DragImage: NSViewRepresentable {
    let result: CaptureResult

    func makeNSView(context: Context) -> DragImageView { DragImageView() }

    func updateNSView(_ view: DragImageView, context: Context) {
        view.result = result
        view.image = result.image
    }
}

private final class DragImageView: NSImageView, NSDraggingSource {
    var result: CaptureResult?

    init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeKey() }

    override func mouseDragged(with event: NSEvent) {
        guard let result else { return }
        let exporter = ScreenshotPromise(data: result.png, filename: result.filename)
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: exporter)
        provider.userInfo = exporter
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(bounds, contents: result.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

private final class ScreenshotPromise: NSObject, NSFilePromiseProviderDelegate {
    let data: Data
    let filename: String

    init(data: Data, filename: String) {
        self.data = data
        self.filename = filename
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { filename }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                             writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            try data.write(to: url, options: .withoutOverwriting)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
