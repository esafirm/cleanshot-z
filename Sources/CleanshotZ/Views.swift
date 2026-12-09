import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - HUD building blocks

let recordRed = Color(red: 1, green: 0.27, blue: 0.23)

extension View {
    /// Neutral dark glass used by every on-screen control: graphite fill over a blur,
    /// a light top edge, a dark outer hairline and a soft drop shadow.
    func hudPanel(radius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color(white: 0.12).opacity(0.8)))
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.05)],
                                              startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
        .overlay { shape.stroke(.black.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct HUDButton: View {
    let title: String
    let symbol: String
    var selected = false
    var tint: Color = .white
    var selectedFill: Color = .white.opacity(0.16)
    var width: CGFloat = 78
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(tint)
                    .frame(height: 24)
                Text(title)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(hovering || selected ? 1 : 0.82))
            .frame(width: width, height: 62)
            .background {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? selectedFill : .white.opacity(hovering ? 0.09 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct HUDDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.13)).frame(width: 1, height: 36).padding(.horizontal, 6)
    }
}

// MARK: - Capture picker (All-In-One bar)

struct PickerView: View {
    @ObservedObject var app: AppController

    var body: some View {
        Group {
            if app.pickerKind == .recording, app.recordingPhase != nil {
                RecordingControlsView(app: app)
            } else {
                bar
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(.snappy(duration: 0.22), value: app.pickerKind)
    }

    private var isRecording: Bool { app.pickerKind == .recording }

    private var bar: some View {
        HStack(spacing: 10) {
            modes
            if isRecording {
                recordingOptions
                    .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
            }
        }
    }

    /// Toggles for what the next recording includes, like CleanShot's recording panel.
    private var recordingOptions: some View {
        HStack(spacing: 2) {
            optionToggle("Mic", on: "mic.fill", off: "mic.slash", value: $app.microphone,
                         help: "Record the microphone")
            optionToggle("Audio", on: "speaker.wave.2.fill", off: "speaker.slash", value: $app.systemAudio,
                         help: "Record system audio")
            optionToggle("Camera", on: "video.fill", off: "video.slash", value: $app.camera,
                         help: "Show your camera in a bubble")
            optionToggle("Cursor", on: "cursorarrow", off: "cursorarrow.slash", value: $app.showsCursor,
                         help: "Show the pointer in the recording")
            optionToggle("Clicks", on: "cursorarrow.click.2", off: "cursorarrow.click", value: $app.showsClicks,
                         help: "Highlight mouse clicks")
                .disabled(!app.showsCursor)
                .opacity(app.showsCursor ? 1 : 0.4)
        }
        .padding(7)
        .hudPanel()
    }

    private func optionToggle(_ title: String, on: String, off: String, value: Binding<Bool>, help: String) -> some View {
        HUDButton(title: title, symbol: value.wrappedValue ? on : off, selected: value.wrappedValue,
                  tint: value.wrappedValue ? .white : .white.opacity(0.5), width: 64) {
            value.wrappedValue.toggle()
        }
        .accessibilityLabel(help)
        .accessibilityValue(value.wrappedValue ? "On" : "Off")
        .help("\(help): \(value.wrappedValue ? "on" : "off")")
    }

    private var modes: some View {
        HStack(spacing: 2) {
            ForEach(Array(Action.captureSources.enumerated()), id: \.element) { index, action in
                let name = action == .fullscreen ? "Fullscreen" : action == .window ? "Window" : "Area"
                let symbol = action == .fullscreen ? "display" : action == .window ? "macwindow" : "viewfinder"
                HUDButton(title: name, symbol: symbol, tint: isRecording ? recordRed : .white) {
                    app.selectCaptureSource(action)
                }
                .accessibilityLabel((isRecording ? "Record " : "Capture ") + name)
                .help("\(isRecording ? "Record" : "Capture") \(name.lowercased()) (\(index + 1))")
            }
            HUDDivider()
            HUDButton(title: "Recording", symbol: isRecording ? "video.fill" : "video", selected: isRecording,
                      tint: isRecording ? recordRed : .white, selectedFill: recordRed.opacity(0.2)) {
                app.pickerKind = isRecording ? .screenshot : .recording
            }
            .help(isRecording ? "Back to screenshots (S)" : "Record the screen (R)")
        }
        .padding(7)
        .hudPanel()
    }
}

// MARK: - Recording controls

/// CleanShot's compact black pill: stop and timer, then pause, restart and delete, split by dividers.
struct RecordingControlsView: View {
    @ObservedObject var app: AppController

    var body: some View {
        let phase = app.recordingPhase
        HStack(spacing: 0) {
            Button(action: app.stopRecording) {
                HStack(spacing: 9) {
                    ZStack {
                        Circle().strokeBorder(stopColor(phase), lineWidth: 2)
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(stopColor(phase)).frame(width: 8, height: 8)
                    }
                    .frame(width: 22, height: 22)
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(label(for: phase))
                            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(stopColor(phase))
                            .contentTransition(.numericText())
                    }
                    .frame(minWidth: 40, alignment: .leading)
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(phase == .stopping)
            .accessibilityLabel(phase == .starting && !app.recordingHasStarted ? "Cancel recording" : "Stop recording")
            .help(phase == .starting && !app.recordingHasStarted ? "Cancel recording" : "Stop and save the recording")

            divider
            segment(phase == .paused ? "play.fill" : "pause.fill",
                    title: phase == .paused ? "Resume recording" : "Pause recording",
                    action: phase == .paused ? app.resumeRecording : app.pauseRecording)
                .disabled(phase != .recording && phase != .paused)
            divider
            segment("arrow.counterclockwise", title: "Restart recording", action: app.restartRecording)
                .disabled(phase != .recording && phase != .paused)
            divider
            segment("trash", title: "Delete recording", action: app.deleteRecording)
                .disabled(phase == .stopping)
        }
        .frame(height: 44)
        .background {
            Capsule(style: .continuous).fill(Color(white: 0.08))
                .overlay { Capsule(style: .continuous).strokeBorder(.white.opacity(0.1)) }
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.15), value: phase)
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.12)).frame(width: 1).frame(maxHeight: .infinity)
    }

    private func segment(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(RecordingSegmentStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func stopColor(_ phase: Recording.Phase?) -> Color {
        switch phase {
        case .recording: recordRed
        case .paused: .orange
        default: .white.opacity(0.7)
        }
    }

    private func label(for phase: Recording.Phase?) -> String {
        switch phase {
        case .starting where !app.recordingHasStarted: "Starting…"
        case .stopping: "Saving…"
        default: app.recordingElapsed
        }
    }
}

private struct RecordingSegmentStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .background(.white.opacity(hovering && isEnabled ? 0.08 : 0))
            .onHover { hovering = $0 }
    }
}

// MARK: - Countdown

@MainActor
final class CountdownModel: ObservableObject {
    let total: Int
    @Published var remaining: Int
    @Published var progress: Double = 0

    init(total: Int) {
        self.total = total
        remaining = total
    }
}

/// Big number with a draining ring, shown before a timed screenshot or a recording starts.
struct CountdownView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: 1 - model.progress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(verbatim: "\(model.remaining)")
                    .font(.system(size: 54, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(countsDown: true))
            }
            .frame(width: 104, height: 104)
            Text("Esc to cancel")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 8)
        }
        .padding(22)
        .hudPanel(radius: 28)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(.snappy, value: model.remaining)
    }
}

// MARK: - Toast

/// Short confirmation pill, like CleanShot's "Text copied" notice.
struct ToastView: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .frame(maxWidth: 360)
        .hudPanel(radius: 24)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Settings

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case shortcuts = "Shortcuts"
    case recording = "Screen Recording"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .recording: "video.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .shortcuts: Color(red: 0.35, green: 0.38, blue: 0.45)
        case .recording: .red
        }
    }
}

private struct SettingsIcon: View {
    let page: SettingsPage

    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(page.color.gradient, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
    }
}

struct SettingsView: View {
    @ObservedObject var app: AppController
    @State private var page: SettingsPage

    init(app: AppController) {
        self.app = app
        _page = State(initialValue: SettingsPage(rawValue: app.initialSettingsPage) ?? .general)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue)
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 22)
                    .frame(height: 52)
                Group {
                    switch page {
                    case .general: general
                    case .shortcuts: shortcuts
                    case .recording: recording
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .padding(.top, -14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: page) { app.finishEditing() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { item in
                Button {
                    page = item
                } label: {
                    HStack(spacing: 10) {
                        SettingsIcon(page: item)
                        Text(item.rawValue).font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(page == item ? 0.08 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.top, 56)
        .padding(.horizontal, 10)
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.035))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.07))
                }
        }
        .padding(8)
    }

    private var general: some View {
        Form {
            Section {
                LabeledContent("Export location") {
                    Label { Text(app.outputFolder.lastPathComponent).foregroundStyle(.secondary) } icon: {
                        Image(systemName: "folder.fill").foregroundStyle(.blue)
                    }
                    .help(app.outputFolder.path(percentEncoded: false))
                    Button("Choose…", action: app.chooseFolder)
                }
            } header: {
                Text("Export")
            } footer: {
                Text("Screenshots saved from Quick Preview and all recordings go to this folder.")
                    .foregroundStyle(.secondary)
            }
            Section("Quick Preview") {
                LabeledContent("Position", value: "Bottom left")
                LabeledContent("Navigate captures", value: "← →")
                LabeledContent("Keep open after copying", value: "Hold ⌥")
            }
        }
    }

    private var recording: some View {
        Form {
            Section {
                Toggle("Record microphone", isOn: $app.microphone)
                Toggle("Record system audio", isOn: $app.systemAudio)
            } header: {
                Text("Audio")
            } footer: {
                Text("You can also switch these in the capture picker before each recording.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show camera", isOn: $app.camera)
            } header: {
                Text("Camera")
            } footer: {
                Text("Shows a camera bubble in the corner of the recording. Drag it to move it, right-click to change its shape or size. It isn’t included when you record a single window.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Countdown", selection: $app.recordingCountdown) {
                    Text("Off").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } header: {
                Text("Start")
            } footer: {
                Text("Counts down in the middle of the screen before recording starts. Press Esc to cancel.")
                    .foregroundStyle(.secondary)
            }
            Section("Pointer") {
                Toggle("Show cursor", isOn: $app.showsCursor)
                Toggle("Highlight clicks", isOn: $app.showsClicks)
                    .disabled(!app.showsCursor)
            }
            Section {
                LabeledContent("Default size reduction") {
                    Text(verbatim: "\(Int((app.compressionReduction * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Slider(value: app.snappedReduction, in: 0.1...0.9)
                        .frame(width: 160)
                        .labelsHidden()
                }
            } header: {
                Text("Compression")
            } footer: {
                Text("Starting point for the Compress option in Annotate and the video editor. Compression is applied when you export, and the original capture is kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Video") {
                LabeledContent("Format", value: "MP4 (H.264)")
                LabeledContent("Frame rate", value: "30 fps")
            }
        }
    }

    private var shortcuts: some View {
        Form {
            if !app.unavailable.isEmpty {
                Section {
                    Label("Some shortcuts are in use by macOS or another app. To use ⌘⇧3, ⌘⇧4, or ⌘⇧5, turn off the matching shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Retry Shortcuts", action: app.refreshShortcuts)
                }
            }
            shortcutSection("General", actions: [.picker, .record, .showPreview])
            shortcutSection("Screenshots", actions: [.area, .window, .fullscreen])
            shortcutSection("Quick Preview", actions: Action.previewActions)
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults", action: app.resetShortcuts)
                }
            }
        }
    }

    private func shortcutSection(_ title: String, actions: [Action]) -> some View {
        Section(title) {
            ForEach(actions) { action in
                LabeledContent {
                    shortcutWell(action)
                } label: {
                    HStack(spacing: 6) {
                        Text(action.title)
                        if app.unavailable.contains(action) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("In use by macOS or another app")
                                .accessibilityLabel("Shortcut unavailable")
                        }
                    }
                    if app.editingShortcut == action {
                        Text(app.shortcutMessage.isEmpty ? "Press a new shortcut, or Esc to cancel." : app.shortcutMessage)
                            .foregroundStyle(app.shortcutMessage.isEmpty ? Color.secondary : Color.orange)
                    }
                }
            }
        }
    }

    private func shortcutWell(_ action: Action) -> some View {
        let editing = app.editingShortcut == action
        let glyphs = app.bindings[action]?.glyphs
        return HStack(spacing: 6) {
            Button {
                app.recordShortcut(action)
            } label: {
                Text(editing ? "Press keys…" : glyphs ?? "Record Shortcut")
                    .font(.system(size: 12, weight: glyphs != nil && !editing ? .semibold : .regular))
                    .foregroundStyle(glyphs == nil || editing ? .secondary : .primary)
                    .frame(width: 136, height: 24)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(glyphs != nil && !editing ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.05))
                            .shadow(color: .black.opacity(glyphs != nil && !editing ? 0.12 : 0), radius: 0.5, y: 0.5)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(editing ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: editing ? 2 : 1)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Change shortcut for \(action.title)")
            .accessibilityValue(glyphs ?? "Unassigned")

            Button(editing ? "Cancel shortcut edit" : "Clear shortcut", systemImage: "xmark.circle.fill") {
                if editing { app.finishEditing() } else { app.clearShortcut(action) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .opacity(editing || glyphs != nil ? 1 : 0)
            .disabled(!editing && glyphs == nil)
            .help(editing ? "Cancel (Esc)" : "Clear shortcut for \(action.title)")
        }
    }
}

// MARK: - Quick Preview overlay

struct PreviewView: View {
    @ObservedObject var app: AppController
    @State private var hovering = false
    private var showsControls: Bool { hovering || app.alwaysShowPreviewControls }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            // Older captures peek out above the card, like a stack.
            if app.items.count > 1 {
                shape.fill(Color(white: 0.22))
                    .overlay { shape.strokeBorder(.white.opacity(0.12)) }
                    .scaleEffect(x: 0.92, y: 1, anchor: .top)
                    .offset(y: -5)
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            }
            ZStack {
                Color(white: 0.08)
                thumbnail
                if showsControls {
                    controls.transition(.opacity)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.16)).allowsHitTesting(false) }
            .overlay { shape.stroke(.black.opacity(0.3), lineWidth: 0.5).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
        }
        .padding(10)
        .environment(\.colorScheme, .dark)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: showsControls)
        .contextMenu { contextMenu }
    }

    @ViewBuilder
    private var thumbnail: some View {
        switch app.currentItem {
        case let .screenshot(result):
            DragImage(result: result) { app.usePreview(.annotate) }
                .accessibilityLabel("Screenshot, \(Int(result.size.width)) by \(Int(result.size.height)) pixels. Drag to share, double-click to annotate.")
        case let .recording(video):
            ZStack {
                if let image = video.thumbnail {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
                if !showsControls, video.isPlayable {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.45), in: Circle())
                }
            }
        case nil:
            EmptyView()
        }
    }

    private var controls: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.85)
                .overlay(Color.black.opacity(0.25))
                .allowsHitTesting(false)
            VStack(spacing: 8) {
                switch app.currentItem {
                case .screenshot:
                    pill("Copy", action: .copy) { app.usePreview(.copy, keep: NSEvent.modifierFlags.contains(.option)) }
                    pill("Save", action: .save) { app.usePreview(.save) }
                case let .recording(video):
                    pill("Play", action: .copy) { app.usePreview(.copy) }.disabled(!video.isPlayable)
                    pill("Show in Finder", action: .save) { app.usePreview(.save) }
                case nil:
                    EmptyView()
                }
            }
            VStack {
                HStack {
                    cornerButton("Remove from Quick Preview", symbol: "trash", action: app.removeCurrentPreview)
                    Spacer()
                    if app.items.count > 1 { pager }
                    Spacer()
                    cornerButton(app.bindings[.dismiss].map { "Hide Quick Preview (\($0.glyphs))" } ?? "Hide Quick Preview",
                                 symbol: "xmark", action: app.hidePreview)
                }
                Spacer()
                HStack(spacing: 6) {
                    cornerButton(editHelp, symbol: "pencil", action: { app.usePreview(.annotate) })
                    cornerButton("Quick Look (Space)", symbol: "eye", action: app.quickLook)
                    Spacer(minLength: 4)
                    infoBadge
                }
            }
            .padding(8)
        }
    }

    private var editHelp: String {
        let name = if case .recording = app.currentItem { "Edit video" } else { "Annotate" }
        return app.bindings[.annotate].map { "\(name) (\($0.glyphs))" } ?? name
    }

    private var currentBytes: Int? {
        switch app.currentItem {
        case let .screenshot(result): result.data.count
        case let .recording(video): video.fileSize
        case nil: nil
        }
    }

    private var infoBadge: some View {
        var text: String
        switch app.currentItem {
        case let .screenshot(result): text = "\(Int(result.size.width)) × \(Int(result.size.height))"
        case let .recording(video): text = video.durationLabel ?? "MP4"
        case nil: text = ""
        }
        if let bytes = currentBytes { text += "  ·  " + Compressor.formatSize(bytes) }
        return Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 4)
            .allowsHitTesting(false)
    }

    private var pager: some View {
        HStack(spacing: 4) {
            Button("Previous capture", systemImage: "chevron.left") { app.movePreview(by: -1) }
                .disabled(app.itemIndex == 0)
            Text("\(app.itemIndex + 1) of \(app.items.count)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            Button("Next capture", systemImage: "chevron.right") { app.movePreview(by: 1) }
                .disabled(app.itemIndex + 1 == app.items.count)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 4)
    }

    private func pill(_ title: String, action: Action, handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 18)
                .frame(minWidth: 76)
                .frame(height: 30)
                .background(Capsule().fill(.white.opacity(0.92)))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .help(app.bindings[action].map { "\(title) (\($0.glyphs))" } ?? title)
    }

    private func cornerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.black.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.88)))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private var contextMenu: some View {
        switch app.currentItem {
        case .screenshot:
            Button("Copy") { app.usePreview(.copy) }
            Button("Save") { app.usePreview(.save) }
            Button("Annotate…") { app.usePreview(.annotate) }
        case .recording:
            Button("Play") { app.usePreview(.copy) }
            Button("Show in Finder") { app.usePreview(.save) }
            Button("Edit Video…") { app.usePreview(.annotate) }
        case nil:
            EmptyView()
        }
        Button("Quick Look", action: app.quickLook)
        Divider()
        Button("Hide Quick Preview", action: app.hidePreview)
        Button("Remove from Quick Preview", action: app.removeCurrentPreview)
    }
}


private struct DragImage: NSViewRepresentable {
    let result: CaptureResult
    var onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> DragImageView { DragImageView() }

    func updateNSView(_ view: DragImageView, context: Context) {
        view.result = result
        view.onDoubleClick = onDoubleClick
        view.image = result.image
    }
}

private final class DragImageView: NSImageView, NSDraggingSource {
    var result: CaptureResult?
    var onDoubleClick: (() -> Void)?

    init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 { onDoubleClick?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let result else { return }
        let exporter = ScreenshotPromise(data: result.data, filename: result.filename)
        let provider = NSFilePromiseProvider(fileType: result.type.identifier, delegate: exporter)
        provider.userInfo = exporter
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(bounds, contents: result.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class ScreenshotPromise: NSObject, NSFilePromiseProviderDelegate {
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


// MARK: - Export compression

/// Export setting shared by Annotate and the video editor. Off exports at full quality.
struct CompressionControl: View {
    @Binding var enabled: Bool
    @Binding var reduction: Double
    /// Size of the export without compression, when known, to estimate the result.
    var originalBytes: Int?
    let note: String
    @State private var showsOptions = false

    private let presets: [(String, Double)] = [("Light", 0.25), ("Medium", 0.5), ("Strong", 0.75)]
    private var percent: Int { Int((reduction * 100).rounded()) }

    var body: some View {
        Button {
            showsOptions.toggle()
        } label: {
            Label(enabled ? "Compressed −\(percent)%" : "Full quality", systemImage: "arrow.down.right.and.arrow.up.left")
                .monospacedDigit()
        }
        .help("Export compression")
        .popover(isPresented: $showsOptions, arrowEdge: .top) { options }
    }

    private var snapped: Binding<Double> {
        Binding(get: { reduction }, set: { reduction = ($0 * 20).rounded() / 20 })
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                Text("Compress on export").font(.headline)
            }
            .toggleStyle(.switch)
            Group {
                HStack {
                    Picker("Preset", selection: snapped) {
                        ForEach(presets, id: \.1) { Text($0.0).tag($0.1) }
                        if !presets.contains(where: { $0.1 == reduction }) {
                            Text("Custom").tag(reduction)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(verbatim: "−\(percent)%")
                        .font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 48, alignment: .trailing)
                }
                Slider(value: snapped, in: 0.1...0.9) {
                    Text("Reduce size by")
                } minimumValueLabel: {
                    Text("10%").font(.caption2)
                } maximumValueLabel: {
                    Text("90%").font(.caption2)
                }
                .labelsHidden()
                if let originalBytes {
                    Text("About \(Compressor.formatSize(Int(Double(originalBytes) * (1 - reduction)))) instead of \(Compressor.formatSize(originalBytes))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }
}
