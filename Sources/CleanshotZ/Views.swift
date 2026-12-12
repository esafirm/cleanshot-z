import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Takes the first click even when the app isn't active, so HUD buttons work in one click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - HUD building blocks

/// Values shared by the on-screen controls so every panel matches.
enum HUD {
    /// Corner radius of a one-row bar, and of the taller stacked panels.
    static let radius: CGFloat = 20
    static let stackRadius: CGFloat = 22
    static let divider = Color.white.opacity(0.12)
    static let hover = Color.white.opacity(0.08)
    /// Sunken fields such as the size wells.
    static let well = Color.black.opacity(0.35)
    static let wellRadius: CGFloat = 9
    /// System red, like the menu bar icon while recording. On the dark HUD it resolves to (1, 0.27, 0.23).
    static let red = Color(nsColor: .systemRed)
}

extension View {
    /// Neutral dark glass used by every on-screen control: graphite fill over a blur,
    /// a light top edge, a dark outer hairline and a soft drop shadow.
    func hudPanel(radius: CGFloat = HUD.radius) -> some View {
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
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Grows a control a little while the pointer is over it.
struct HoverGrow: ViewModifier {
    var scale: CGFloat = 1.04
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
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
                    .fill(selected ? selectedFill : hovering ? HUD.hover : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct HUDDivider: View {
    var body: some View {
        Rectangle().fill(HUD.divider).frame(width: 1, height: 36).padding(.horizontal, 6)
    }
}

// MARK: - Capture picker (All-In-One bar)

/// CleanShot's All-In-One bar: capture modes in one panel, the area size and shape in a second.
struct PickerView: View {
    @ObservedObject var app: AppController

    var body: some View {
        HStack(spacing: 10) {
            modes
            sizePanel
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private var modes: some View {
        HStack(spacing: 2) {
            mode("Area", symbol: "viewfinder", key: "A") { app.begin(.area) }
            mode("Fullscreen", symbol: "display", key: "F") { app.begin(.fullscreen) }
            mode("Window", symbol: "macwindow", key: "W") { app.begin(.window) }
            mode("Scrolling", symbol: "arrow.down", key: "S") { app.begin(.area, purpose: .scrolling) }
            timer
            HUDDivider()
            mode("OCR", symbol: "textformat", key: "O") { app.begin(.area, purpose: .ocr) }
            HUDDivider()
            mode("Recording", symbol: "video", key: "R") { app.begin(.area, purpose: .recording) }
                .disabled(app.isRecording)
        }
        .padding(7)
        .hudPanel()
    }

    /// Self-timer for the next screenshot. Shows the delay when one is set.
    private var timer: some View {
        Menu {
            Picker("Self-Timer", selection: $app.selfTimer) {
                Text("Off").tag(0)
                ForEach(CaptureOptions.delays, id: \.self) { Text("\($0) Seconds").tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HUDButton(title: app.selfTimer == 0 ? "Timer" : "\(app.selfTimer)s", symbol: "timer",
                      selected: app.selfTimer > 0, width: 84) {}
                .allowsHitTesting(false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Self-timer for screenshots (T)")
    }

    private func mode(_ title: String, symbol: String, key: String, action: @escaping () -> Void) -> some View {
        HUDButton(title: title, symbol: symbol, width: 84, action: action)
            .help("\(title) (\(key))")
    }

    /// Size wells and the aspect menu. The wells show the previous area until a fixed size is typed.
    private var sizePanel: some View {
        HStack(spacing: 8) {
            SizeWell(value: sizeBinding(\.width))
                .help("Width in pixels. Type a size to capture a fixed area.")
            Text(verbatim: "×").font(.system(size: 15)).foregroundStyle(.white.opacity(0.55))
            SizeWell(value: sizeBinding(\.height))
                .help("Height in pixels. Type a size to capture a fixed area.")
            HUDDivider()
            Menu {
                Picker("Shape", selection: $app.selectionAspect) {
                    ForEach(CaptureOptions.shapes, id: \.tag) { Text($0.title).tag($0.tag) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Button("Capture Previous Area (P)", action: app.capturePreviousArea)
                    .disabled(app.lastArea == nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "crop").font(.system(size: 19))
                    if app.selectionAspect != "free" {
                        Text(app.selectionAspect == "fixed" ? "Fixed" : app.selectionAspect)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).opacity(0.7)
                }
                .foregroundStyle(.white.opacity(0.9))
                .frame(height: 62)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Area shape and previous area")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .hudPanel()
    }

    /// Shown in pixels like the selection badge. The stored sizes are points.
    private func sizeBinding(_ side: WritableKeyPath<CGSize, CGFloat>) -> Binding<Int> {
        let scale = NSScreen.atPointer?.backingScaleFactor ?? 2
        return Binding {
            let size = app.selectionAspect == "fixed" ? app.fixedSize : (app.lastArea?.rect.size ?? app.fixedSize)
            return Int((size[keyPath: side] * scale).rounded())
        } set: { pixels in
            var size = app.selectionAspect == "fixed" ? app.fixedSize : (app.lastArea?.rect.size ?? app.fixedSize)
            size[keyPath: side] = (CGFloat(min(max(pixels, 10), 20_000)) / scale).rounded()
            app.fixedSize = size
            app.selectionAspect = "fixed"
        }
    }
}

/// A dark numeric well, like the width and height fields in CleanShot's bar.
struct SizeWell: View {
    @Binding var value: Int

    var body: some View {
        TextField("", value: $value, format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 17, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: 66, height: 36)
            .background(RoundedRectangle(cornerRadius: HUD.wellRadius, style: .continuous).fill(HUD.well))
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
        .animation(Motion.fade, value: phase)
    }

    private var divider: some View {
        Rectangle().fill(HUD.divider).frame(width: 1).frame(maxHeight: .infinity)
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
        .buttonStyle(CellStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func stopColor(_ phase: Recording.Phase?) -> Color {
        switch phase {
        case .recording: HUD.red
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

/// Lighter fill on hover, dimmed when pressed, faded when disabled.
struct CellStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .background(hovering && isEnabled ? HUD.hover : .clear)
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
        .animation(Motion.snap, value: model.remaining)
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

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case shortcuts = "Shortcuts"
    case quickAccess = "Quick Access"
    case screenshots = "Screenshots"
    case recording = "Screen Recording"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .quickAccess: "rectangle.on.rectangle"
        case .screenshots: "camera.viewfinder"
        case .recording: "video.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .shortcuts: Color(red: 0.35, green: 0.38, blue: 0.45)
        case .quickAccess: .green
        case .screenshots: .blue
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
    private var page: SettingsPage {
        get { app.settingsPage }
        nonmutating set { app.settingsPage = newValue }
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
                    case .quickAccess: quickAccess
                    case .screenshots: screenshots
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
        .onChange(of: app.settingsPage) { app.finishEditing() }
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
            StartAtLoginSection()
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
            FileNameSection(pattern: $app.fileNamePattern)
            Section {
                AfterCaptureTable(app: app)
            } header: {
                Text("After Capture")
                Text("Decide what should happen after taking a screenshot or recording a video.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Keep captures", selection: $app.historyRetention) {
                    Text("Off").tag(-1)
                    Text("1 day").tag(1)
                    Text("1 week").tag(7)
                    Text("1 month").tag(30)
                    Text("Forever").tag(0)
                }
                LabeledContent("\(captureCount) captures") {
                    Button("Show History", action: app.toggleHistory)
                    Button("Clear…", role: .destructive, action: app.confirmClearHistory)
                        .disabled(captureCount == 0)
                }
            } header: {
                Text("Capture History")
            } footer: {
                Text("A copy of every capture is kept so you can restore it to Quick Preview later.")
                    .foregroundStyle(.secondary)
            }
            StudioProjectsSection(app: app, history: app.history)
            AboutSection(app: app, updates: app.updates)
        }
    }

    private var captureCount: Int { app.history.entries.count - app.history.studioEntries.count }

    private var quickAccess: some View {
        Form {
            Section("Overlay") {
                Picker("Position on screen", selection: $app.previewOnRight) {
                    Text("Left").tag(false)
                    Text("Right").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("Close automatically", selection: $app.previewAutoClose) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 30, 60], id: \.self) { Text("After \($0) seconds").tag($0) }
                }
            }
            Section {
                LabeledContent("Move between captures", value: "↑ ↓")
                LabeledContent("Hide the stack", value: "Slide down")
                LabeledContent("Close a capture", value: "Swipe toward the edge")
                LabeledContent("Keep open after copying", value: "Hold ⌥")
                LabeledContent("Quick Look", value: "Space")
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Right-click a capture to pin it, rotate it, open it in another app or send it with Mail.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var screenshots: some View {
        Form {
            Section {
                Toggle("Show magnifier", isOn: $app.showMagnifier)
                Toggle("Freeze screen while selecting", isOn: $app.freezeScreen)
            } header: {
                Text("Area selection")
            } footer: {
                Text("Arrow keys move the pointer by one point, or ten with Shift. Hold Shift to lock the shape, Option to draw from the center, and Space to move the selection.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Self-timer", selection: $app.selfTimer) {
                    Text("Off").tag(0)
                    ForEach(CaptureOptions.delays, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Toggle("Hide desktop icons while capturing", isOn: $app.hideDesktopIcons)
            } header: {
                Text("Capture")
            } footer: {
                Text("The self-timer counts down after you pick an area, window or screen, so you can open menus or hover first. The screen isn’t frozen while it runs.")
                    .foregroundStyle(.secondary)
            }
            Section("Shape") {
                Picker("Area shape", selection: $app.selectionAspect) {
                    ForEach(CaptureOptions.shapes, id: \.tag) { Text($0.title).tag($0.tag) }
                }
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
                Text("You can also switch these in the recording options before each recording.")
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
                    ForEach(CaptureOptions.delays, id: \.self) { Text("\($0) seconds").tag($0) }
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
                Picker("Show keystrokes", selection: $app.keystrokes) {
                    ForEach(KeystrokeMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Hide notifications", isOn: $app.hidesNotifications)
            } header: {
                Text("Screen")
            } footer: {
                Text("Keystrokes show at the bottom of the recorded area and need Accessibility access. Shortcuts only shows keys pressed with ⌘, ⌃ or ⌥. Password fields are never shown. Hide notifications leaves banners out of the video without turning on Do Not Disturb. Neither applies when you record a single window.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Default size reduction") {
                    Text(verbatim: "\(Int((app.compressionReduction * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Slider(value: $app.compressionReduction.fivePercentSteps, in: 0.1...0.9)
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
            if !app.systemConflicts.isEmpty {
                Section {
                    Label("macOS uses some of these keys for its own screenshots, so they open the macOS tool instead. Turn off the macOS screenshot shortcuts to use them here.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Turn Off macOS Shortcuts", action: app.turnOffSystemShortcuts)
                }
            } else if !app.unavailable.isEmpty {
                Section {
                    Label("Some shortcuts are in use by macOS or another app. To use ⌘⇧3, ⌘⇧4, or ⌘⇧5, turn off the matching shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Retry Shortcuts", action: app.refreshShortcuts)
                }
            }
            shortcutSection("General", actions: [.picker, .record, .recordStudio, .showPreview, .history])
            shortcutSection("Screenshots", actions: [.area, .window, .fullscreen, .previousArea, .scrolling, .ocr])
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

/// Fixed sizes of the Quick Preview stack. Every card is the same size, whatever the capture's shape.
enum PreviewLayout {
    static let card = CGSize(width: 240, height: 150)
    static let spacing: CGFloat = 10
    /// Room around the cards for their shadow.
    static let margin: CGFloat = 10
    /// Room above the top card for the older captures peeking out behind it.
    static let peek: CGFloat = 6
    static let tab = CGSize(width: 104, height: 40)
    /// How far the stack must be slid down to fold away.
    static let collapseDistance: CGFloat = 60
    /// How far a card must be swiped toward the screen edge to close.
    static let dismissDistance: CGFloat = 80

    /// How many cards fit in `height` points.
    static func capacity(height: CGFloat) -> Int {
        max(1, Int((height - 2 * margin - peek + spacing) / (card.height + spacing)))
    }

    /// The panel size for `count` cards, or for the tab when collapsed.
    static func size(cards count: Int, hidden: Bool, collapsed: Bool) -> CGSize {
        if collapsed { return CGSize(width: tab.width + 2 * margin, height: tab.height + 2 * margin) }
        let cards = CGFloat(max(count, 1))
        return CGSize(width: card.width + 2 * margin,
                      height: cards * card.height + (cards - 1) * spacing + 2 * margin + (hidden ? peek : 0))
    }
}

extension PreviewItem {
    var thumbnailImage: NSImage? {
        switch self {
        case let .screenshot(result): result.image
        case let .recording(video): video.thumbnail
        }
    }
}

/// CleanShot's Quick Access overlay: same-size cards stacked in the screen corner, newest at the bottom.
/// Sliding the stack down folds it into a tab.
struct PreviewView: View {
    @ObservedObject var app: AppController

    private var alignment: Alignment { app.previewOnRight ? .bottomTrailing : .bottomLeading }
    private var pullProgress: CGFloat { min(app.previewPull / PreviewLayout.collapseDistance, 1) }

    /// Follows the pull up to the fold point, then resists.
    private var pullOffset: CGFloat {
        let pull = app.previewPull, limit = PreviewLayout.collapseDistance
        return pull <= limit ? pull : limit + (pull - limit) * 0.3
    }

    var body: some View {
        ZStack(alignment: alignment) {
            if app.previewCollapsed {
                PreviewTab(app: app)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: app.previewOnRight ? .bottomTrailing : .bottomLeading)))
            } else {
                stack
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(PreviewLayout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .environment(\.colorScheme, .dark)
        .animation(Motion.snap, value: app.items.map(\.id))
    }

    private var stack: some View {
        let hidden = app.items.count > app.previewCapacity
        let shown = app.shownPreviews.map { ShownPreview(index: $0, item: app.items[$0]) }
        return VStack(spacing: PreviewLayout.spacing) {
            ForEach(shown) { card in
                PreviewCard(app: app, index: card.index, item: card.item, marked: shown.count > 1 && app.itemIndex == card.index)
                    .background(alignment: .top) {
                        if hidden, card.index == shown.first?.index { olderPeek }
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: app.previewOnRight ? .trailing : .leading).combined(with: .opacity)
                    ))
            }
        }
        .padding(.top, hidden ? PreviewLayout.peek : 0)
        .opacity(1 - pullProgress * 0.3)
        .overlay(alignment: .top) {
            pullIndicator
                .offset(y: -34)
                .opacity(pullProgress)
                .allowsHitTesting(false)
        }
        .offset(y: pullOffset)
    }

    /// Older captures that don't fit peek out above the top card.
    private var olderPeek: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return shape.fill(Color(white: 0.22))
            .overlay { shape.strokeBorder(.white.opacity(0.12)) }
            .frame(width: PreviewLayout.card.width * 0.92, height: 20)
            .offset(y: -PreviewLayout.peek)
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            .help("\(app.items.count - app.shownPreviews.count) older captures")
    }

    /// Says the stack is about to fold, and when letting go will fold it.
    private var pullIndicator: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold))
            Text(pullProgress >= 1 ? "Release to hide" : "Slide down to hide")
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Capsule().fill(Color(white: 0.1).opacity(0.92)))
        .overlay(Capsule().strokeBorder(.white.opacity(pullProgress >= 1 ? 0.4 : 0.14)))
        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        .animation(Motion.fade, value: pullProgress >= 1)
    }
}

private struct ShownPreview: Identifiable {
    let index: Int
    let item: PreviewItem
    var id: String { item.id }
}

/// The folded stack: the newest capture in miniature, how many are waiting, and a chevron to unfold.
private struct PreviewTab: View {
    @ObservedObject var app: AppController

    var body: some View {
        Button(action: app.expandPreview) {
            HStack(spacing: 0) {
                miniature
                Spacer(minLength: 6)
                Text(verbatim: "\(app.items.count)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                Spacer(minLength: 6)
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.leading, 7)
            .padding(.trailing, 13)
            .frame(width: PreviewLayout.tab.width, height: PreviewLayout.tab.height)
            .background(Capsule().fill(Color(white: 0.1)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .modifier(HoverGrow())
        .accessibilityLabel(app.items.count == 1 ? "Show the hidden capture" : "Show \(app.items.count) hidden captures")
        .help("Show Quick Preview")
    }

    private var miniature: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack {
            if app.items.count > 1 {
                shape.fill(Color(white: 0.3))
                    .frame(width: 34, height: 22)
                    .offset(y: -5)
            }
            Group {
                if let image = app.items.last?.thumbnailImage {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Color(white: 0.2)
                }
            }
            .frame(width: 40, height: 26)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.2)) }
        }
        .frame(height: 32, alignment: .bottom)
    }
}

/// One capture in the stack. Hovering it makes it the capture that shortcuts and the menu act on.
private struct PreviewCard: View {
    @ObservedObject var app: AppController
    let index: Int
    let item: PreviewItem
    /// Marks the card the keyboard acts on when there are several.
    let marked: Bool
    @State private var hovering = false
    private var showsControls: Bool { hovering || (app.alwaysShowPreviewControls && app.itemIndex == index) }

    /// Follows a sideways swipe toward the screen edge, and resists one away from it.
    private var swipeOffset: CGFloat {
        guard app.itemIndex == index else { return 0 }
        let edge: CGFloat = app.previewOnRight ? 1 : -1, toward = app.previewSwipe * edge
        return (toward >= 0 ? toward : toward * 0.3) * edge
    }

    /// Fades as the swipe nears the point where letting go closes the card.
    private var swipeOpacity: CGFloat {
        let toward = swipeOffset * (app.previewOnRight ? 1 : -1)
        return 1 - min(max(toward, 0) / PreviewLayout.dismissDistance, 1) * 0.5
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            Color(white: 0.08)
            thumbnail
            if showsControls {
                controls.transition(.opacity)
            }
        }
        .frame(width: PreviewLayout.card.width, height: PreviewLayout.card.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(marked ? 0.55 : 0.16), lineWidth: marked ? 1.5 : 1).allowsHitTesting(false) }
        .overlay { shape.stroke(.black.opacity(0.3), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
        .offset(x: swipeOffset)
        .opacity(swipeOpacity)
        .onHover { inside in
            hovering = inside
            if inside { app.selectPreview(index) }
        }
        .animation(Motion.fade, value: showsControls)
        .animation(Motion.fade, value: marked)
        .contextMenu { contextMenu }
    }

    /// The capture fitted inside the card over a blurred fill of itself, so odd shapes don't leave bars.
    @ViewBuilder
    private var thumbnail: some View {
        if let image = item.thumbnailImage {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: PreviewLayout.card.width, height: PreviewLayout.card.height)
                .blur(radius: 16)
                .opacity(0.45)
                .allowsHitTesting(false)
        }
        switch item {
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
        }
    }

    private var controls: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.85)
                .overlay(Color.black.opacity(0.25))
                .allowsHitTesting(false)
            VStack(spacing: 8) {
                switch item {
                case let .screenshot(result):
                    pill("Copy", action: .copy) { app.usePreview(.copy, keep: NSEvent.modifierFlags.contains(.option)) }
                    pill(result.fileURL == nil ? "Save" : "Show in Finder", action: .save) { app.usePreview(.save) }
                case let .recording(video):
                    pill("Play", action: .copy) { app.usePreview(.copy) }.disabled(!video.isPlayable)
                    pill("Show in Finder", action: .save) { app.usePreview(.save) }
                }
            }
            VStack {
                HStack {
                    if canPin {
                        cornerButton("Pin to the Screen", symbol: "pin.fill", action: app.pinCurrent)
                    }
                    Spacer()
                    cornerButton("Close", symbol: "xmark", action: app.removeCurrentPreview)
                }
                Spacer()
                HStack(spacing: 6) {
                    if !isGIF {
                        cornerButton(editHelp, symbol: "pencil", action: { app.usePreview(.annotate) })
                    }
                    Spacer(minLength: 4)
                    infoBadge
                    Spacer(minLength: 4)
                    cornerButton("Quick Look (Space)", symbol: "eye.fill", action: app.quickLook)
                }
            }
            .padding(8)
        }
    }

    private var canPin: Bool {
        if case let .screenshot(result) = item { result.type != .gif } else { false }
    }

    private var isGIF: Bool {
        if case let .screenshot(result) = item { result.type == .gif } else { false }
    }

    private var editHelp: String {
        let name = if item.isStudio { "Edit in Studio" } else if case .recording = item { "Edit video" } else { "Annotate" }
        return app.bindings[.annotate].map { "\(name) (\($0.glyphs))" } ?? name
    }

    private var infoBadge: some View {
        var text: String
        let bytes: Int?
        switch item {
        case let .screenshot(result):
            text = (result.type == .gif ? "GIF  ·  " : "") + "\(Int(result.size.width)) × \(Int(result.size.height))"
            bytes = result.data.count
        case let .recording(video):
            text = video.durationLabel ?? "MP4"
            bytes = video.fileSize
        }
        if let bytes { text += "  ·  " + Compressor.formatSize(bytes) }
        return Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 4)
            .allowsHitTesting(false)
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
        .modifier(HoverGrow())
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
        .modifier(HoverGrow(scale: 1.12))
        .accessibilityLabel(title)
        .help(title)
    }

    /// CleanShot's Quick Access menu.
    @ViewBuilder
    private var contextMenu: some View {
        switch item {
        case let .screenshot(result):
            if result.type != .gif {
                Button("Open Annotation Tool…", systemImage: "pencil") { app.usePreview(.annotate) }
                Button("Pin to the Screen", systemImage: "pin.fill", action: app.pinCurrent)
                Button("Rotate Left", systemImage: "rotate.left.fill", action: app.rotateCurrentLeft)
                Divider()
            }
        case .recording:
            Button("Open Video Editor…", systemImage: "film") { app.usePreview(.annotate) }
            Divider()
        }
        Button("Quick Look", action: app.quickLook)
        Divider()
        Button("Show in Finder", action: app.showCurrentInFinder)
        Menu("Open With") {
            ForEach(app.openWithApps, id: \.self) { url in
                Button {
                    app.openCurrent(with: url)
                } label: {
                    Label { Text(OpenWith.name(url)) } icon: { Image(nsImage: OpenWith.icon(url)) }
                }
            }
        }
        Button("Open in Mail…", action: app.mailCurrent)
        Divider()
        Button("Temporarily Hide", action: app.hidePreview)
        Button("Close", action: app.removeCurrentPreview)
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

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                Text("Compress on export").font(.headline)
            }
            .toggleStyle(.switch)
            Group {
                HStack {
                    Picker("Preset", selection: $reduction.fivePercentSteps) {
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
                Slider(value: $reduction.fivePercentSteps, in: 0.1...0.9) {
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

/// Registers the app as a login item. macOS owns the state, so the toggle reads it back instead of keeping its own.
struct StartAtLoginSection: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?

    var body: some View {
        Section {
            Toggle("Start at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: setEnabled
            ))
            if status == .requiresApproval {
                LabeledContent("Allow Cleanshot Z in Login Items to finish turning this on.") {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                .foregroundStyle(.secondary)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            Text("Startup")
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            self.error = "Couldn’t change the login item: \(error.localizedDescription)"
        }
        status = SMAppService.mainApp.status
    }
}

/// CleanShot's After Capture table: one row per action, with Screenshot and Recording checkboxes.
private struct AfterCaptureTable: View {
    @ObservedObject var app: AppController

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
            GridRow {
                Text("Action")
                Text("Screenshot").gridColumnAlignment(.center)
                Text("Recording").gridColumnAlignment(.center)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.bottom, 8)
            ForEach(AfterCaptureAction.allCases) { action in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(action.title).frame(maxWidth: .infinity, alignment: .leading)
                    cell(action, recording: false).frame(width: 80)
                    cell(action, recording: true).frame(width: 80)
                }
                .frame(height: 30)
            }
        }
    }

    @ViewBuilder
    private func cell(_ action: AfterCaptureAction, recording: Bool) -> some View {
        if recording ? !action.forRecordings : !action.forScreenshots {
            Text("—").foregroundStyle(.tertiary)
        } else if recording, action == .save {
            Toggle("Save recordings", isOn: .constant(true))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(true)
                .help("Recordings are always written to the export folder.")
        } else {
            Toggle("\(action.title) for \(recording ? "recordings" : "screenshots")", isOn: Binding(
                get: { app.afterCapture.contains(action, recording: recording) },
                set: { app.afterCapture.set(action, recording: recording, on: $0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
        }
    }
}

/// The version, update checks and the setup guide, at the bottom of General.
private struct AboutSection: View {
    let app: AppController
    @ObservedObject var updates: Updates

    var body: some View {
        Section {
            LabeledContent("Version") {
                Text(Updates.version).foregroundStyle(.secondary).textSelection(.enabled)
                if updates.isAvailable {
                    Button("Check for Updates…", action: updates.checkForUpdates)
                }
            }
            if updates.isAvailable {
                Toggle("Check for updates automatically", isOn: $updates.automaticallyChecks)
            }
            LabeledContent("Permissions and shortcuts") {
                Button("Show Setup Guide…", action: app.showSetupGuide)
            }
        } header: {
            Text("About")
        }
    }
}

/// The file name pattern, with a menu of tokens and the name the next screenshot would get.
private struct FileNameSection: View {
    @Binding var pattern: String

    var body: some View {
        Section {
            LabeledContent("Pattern") {
                HStack(spacing: 6) {
                    TextField("Pattern", text: $pattern, prompt: Text(FileNamePattern.standard))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(FileNamePattern.tokens, id: \.token) { item in
                            Button("\(item.token)    \(item.example)") { pattern += item.token }
                        }
                        Divider()
                        Button("Reset to Default") { pattern = FileNamePattern.standard }
                    } label: {
                        Image(systemName: "curlybraces")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Insert a token")
                }
                .frame(maxWidth: 300)
            }
            LabeledContent("Example") {
                Text(verbatim: "\(FileNamePattern.name(pattern, type: "Screenshot", date: .now)).png")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        } header: {
            Text("File Name")
        } footer: {
            Text("Tokens in braces are filled in for each capture. A name that’s taken gets a number.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Studio projects keep raw footage, so they get their own limit, separate from capture history.
private struct StudioProjectsSection: View {
    @ObservedObject var app: AppController
    @ObservedObject var history: CaptureHistory
    @State private var size: Int64?

    var body: some View {
        Section {
            Picker("Keep Studio projects", selection: $app.studioRetention) {
                Text("1 day").tag(1)
                Text("1 week").tag(7)
                Text("1 month").tag(30)
                Text("Forever").tag(0)
            }
            LabeledContent(summary) {
                Button("Remove…", role: .destructive, action: app.confirmClearStudio)
                    .disabled(history.studioEntries.isEmpty)
            }
        } header: {
            Text("Studio Projects")
        } footer: {
            Text("Studio recordings are kept as projects so you can edit them again. A project is removed once it hasn’t been edited for this long. Videos you exported stay.")
                .foregroundStyle(.secondary)
        }
        .task(id: history.studioEntries.map(\.id)) {
            let folder = StudioLibrary.defaultFolder
            size = await Task.detached(priority: .utility) { StudioLibrary.size(of: folder) }.value
        }
    }

    private var summary: String {
        let count = history.studioEntries.count
        let projects = count == 1 ? "1 project" : "\(count) projects"
        guard let size else { return projects }
        return "\(projects), \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }
}
