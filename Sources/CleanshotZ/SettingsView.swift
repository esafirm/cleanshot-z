import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Settings

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case shortcuts = "Shortcuts"
    case quickAccess = "Quick Access"
    case screenshots = "Screenshots"
    case recording = "Screen Recording"
    case studio = "Studio"
    case advanced = "Advanced"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .quickAccess: "rectangle.on.rectangle"
        case .screenshots: "camera.viewfinder"
        case .recording: "video.fill"
        case .studio: "sparkles.tv"
        case .advanced: "gearshape.2.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .shortcuts: Color(red: 0.35, green: 0.38, blue: 0.45)
        case .quickAccess: .green
        case .screenshots: .blue
        case .recording: .red
        case .studio: .purple
        case .advanced: Color(red: 0.35, green: 0.38, blue: 0.45)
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
                    case .studio: StudioSettingsPage(app: app)
                    case .advanced: AdvancedSettingsPage(app: app)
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
                Text(
                    """
                    Arrow keys move the pointer by one point, or ten with Shift. \
                    Hold Shift to lock the shape, Option to draw from the center, and Space to move the selection.
                    """
                )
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
                Text(
                    """
                    The self-timer counts down after you pick an area, window or screen, so you can open menus or hover first. \
                    The screen isn’t frozen while it runs.
                    """
                )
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
                Text(
                    """
                    Shows a camera bubble in the corner of the recording. Drag it to move it, right-click to change its shape or size. \
                    It isn’t included when you record a single window.
                    """
                )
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
                Text(
                    """
                    Keystrokes show at the bottom of the recorded area and need Accessibility access. \
                    Shortcuts only shows keys pressed with ⌘, ⌃ or ⌥. Password fields are never shown. \
                    Hide notifications leaves banners out of the video without turning on Do Not Disturb. \
                    Neither applies when you record a single window.
                    """
                )
                .foregroundStyle(.secondary)
            }
        }
    }

    private var shortcuts: some View {
        Form {
            if !app.systemConflicts.isEmpty {
                Section {
                    Label(
                        """
                        macOS uses some of these keys for its own screenshots, so they open the macOS tool instead. \
                        Turn off the macOS screenshot shortcuts to use them here.
                        """,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    Button("Turn Off macOS Shortcuts", action: app.turnOffSystemShortcuts)
                }
            } else if !app.unavailable.isEmpty {
                Section {
                    Label(
                        """
                        Some shortcuts are in use by macOS or another app. \
                        To use ⌘⇧3, ⌘⇧4, or ⌘⇧5, turn off the matching shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.
                        """,
                        systemImage: "exclamationmark.triangle.fill"
                    )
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
struct AboutSection: View {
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
struct StudioProjectsSection: View {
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
            Text(
                """
                Studio recordings are kept as projects so you can edit them again. \
                A project is removed once it hasn’t been edited for this long. Videos you exported stay.
                """
            )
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
