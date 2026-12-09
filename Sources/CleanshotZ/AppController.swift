import AppKit
import Carbon
import SwiftUI

enum PreviewItem {
    case screenshot(CaptureResult)
    case recording(VideoPreview)
}

enum CaptureKind: String, CaseIterable, Identifiable {
    case screenshot = "Screenshot"
    case recording = "Recording"

    var id: Self { self }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Cleanshot Z"

    @Published private(set) var bindings = Shortcut.defaults
    @Published private(set) var unavailable: Set<Action> = []
    @Published private(set) var editingShortcut: Action?
    @Published private(set) var shortcutMessage = ""
    @Published private(set) var items: [PreviewItem] = []
    @Published private(set) var itemIndex = 0
    @Published private(set) var outputFolder: URL
    @Published var pickerKind: CaptureKind = .screenshot
    @Published private(set) var recordingPhase: Recording.Phase?
    @Published var systemAudio: Bool {
        didSet { defaults.set(systemAudio, forKey: "systemAudio") }
    }

    private let defaults = UserDefaults.standard
    private let shortcuts = GlobalShortcuts()
    private let recordingPlayer = RecordingPlayer()
    private var statusItem: NSStatusItem?
    private var recordingTimer: Timer?
    private var shortcutMonitor: Any?
    private var settingsWindow: NSWindow?
    private var picker: CapturePanel?
    private var preview: CapturePanel?
    private var selection: Selection?
    private var screenshotSelection: Task<Void, Never>?
    private var recording: Recording?
    private var captureInProgress = false
    private var requestedPermission = false
    private var quitAfterRecording = false

    var currentItem: PreviewItem? { items.indices.contains(itemIndex) ? items[itemIndex] : nil }
    var isRecording: Bool { recording != nil }

    override init() {
        outputFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        systemAudio = UserDefaults.standard.bool(forKey: "systemAudio")
        super.init()
        if let path = defaults.string(forKey: "outputFolder") {
            outputFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        if let data = defaults.data(forKey: "shortcutBindings"),
           let saved = try? JSONDecoder().decode([Action: Shortcut].self, from: data) {
            bindings = saved
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        shortcuts.onPress = { [weak self] action in self?.perform(action) }
        refreshShortcuts()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        screenshotSelection?.cancel()
        guard let recording else { return .terminateNow }
        quitAfterRecording = true
        recording.stop()
        return .terminateLater
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        selection?.complete(nil)
    }

    private func refreshMenu() {
        updateStatusItem()
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let recordingPhase {
            let title: String
            switch recordingPhase {
            case .starting: title = "Cancel Recording"
            case .recording: title = "Stop Recording"
            case .stopping: title = "Saving Recording…"
            }
            let stop = menuItem(for: .record, title: title)
            stop.isEnabled = recordingPhase != .stopping
            menu.addItem(stop)
            menu.addItem(.separator())
        }

        for action in [.picker] + Action.captureSources {
            menu.addItem(menuItem(for: action))
        }
        if recordingPhase == nil {
            menu.addItem(.separator())
            menu.addItem(menuItem(for: .record))
        }

        menu.addItem(.separator())
        let recent = menuItem(for: .showPreview, title: items.count > 1 ? "Show Quick Preview (\(items.count))" : nil)
        recent.isEnabled = currentItem != nil
        menu.addItem(recent)

        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        let quit = NSMenuItem(title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    private func menuItem(for action: Action, title: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title ?? action.title, action: #selector(menuCapture(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action.rawValue
        item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
        if let shortcut = bindings[action], !unavailable.contains(action) {
            item.keyEquivalent = shortcut.menuEquivalent
            item.keyEquivalentModifierMask = shortcut.eventModifiers
        }
        return item
    }

    private func updateStatusItem() {
        let icon = recording == nil ? "viewfinder" : "record.circle.fill"
        guard let button = statusItem?.button else { return }
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: appName)
        button.imagePosition = .imageLeading
        button.contentTintColor = recording == nil ? nil : .systemRed
        button.toolTip = recording == nil ? appName : "\(appName) is recording"
        updateRecordingTime()
    }

    private func updateRecordingTime() {
        let elapsed = recording.flatMap { $0.startedAt?.duration(to: .now) }
        let title = elapsed?.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))) ?? ""
        statusItem?.button?.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]
        )
    }

    private func recordingDidChange() {
        recordingPhase = recording?.phase
        recordingTimer?.invalidate()
        recordingTimer = nil
        if recordingPhase == .recording {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRecordingTime() }
            }
            RunLoop.main.add(timer, forMode: .common)
            recordingTimer = timer
        }
        refreshMenu()
    }

    @objc private func menuCapture(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = Action(rawValue: raw) else { return }
        Task { @MainActor in perform(action) }
    }

    private func perform(_ action: Action) {
        if action == .record, let recording {
            recording.stop()
            return
        }
        if let selection {
            selection.complete(nil)
            return
        }
        guard !captureInProgress else { return }
        switch action {
        case .picker: showPicker(kind: .screenshot)
        case .record: showPicker(kind: .recording)
        case .showPreview:
            closePicker()
            reopenPreview()
        case .area, .window, .fullscreen: begin(action, video: false)
        default: break
        }
    }

    func begin(_ action: Action, video: Bool) {
        closePicker()
        guard !captureInProgress, selection == nil, !video || recording == nil, checkPermission() else { return }
        if action == .fullscreen {
            guard let screen = NSScreen.atPointer, let display = screen.displayID else {
                showError("Couldn’t capture the display", CaptureError.noDisplay.localizedDescription)
                return
            }
            receive(.display(display, nil), screen: screen, copy: false, video: video)
            return
        }
        if !video {
            selectScreenshot(window: action == .window)
            return
        }

        let selection = Selection(mode: action == .window ? .window : .area, isRecording: video)
        self.selection = selection
        let restorePreview = preview?.isVisible == true
        if restorePreview { preview?.orderOut(nil) }
        selection.onFinish = { [weak self] source, screen, copy in
            guard let self else { return }
            self.selection = nil
            if restorePreview { self.preview?.orderFrontRegardless() }
            if let source { self.receive(source, screen: screen, copy: copy, video: video) }
        }
        guard selection.show() else {
            selection.complete(nil)
            showError("Couldn’t start capture", CaptureError.noDisplay.localizedDescription)
            return
        }
        Task { @MainActor [weak self, weak selection] in
            do {
                let content = try await ScreenCapture.content()
                let pid = ProcessInfo.processInfo.processIdentifier
                let candidates = content.windows.filter {
                    $0.windowLayer == 0 && $0.owningApplication?.processID != pid && !$0.frame.isEmpty
                }
                let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                             kCGNullWindowID) as? [[String: Any]]
                let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.windowID, $0) })
                selection?.windows = windowInfo?.compactMap {
                    guard let id = $0[kCGWindowNumber as String] as? CGWindowID else { return nil }
                    return byID[id]
                } ?? candidates
                selection?.loadingWindows = false
            } catch {
                selection?.loadingWindows = false
                if action == .window, let selection {
                    selection.complete(nil)
                    self?.showError("Couldn’t find windows", error.localizedDescription)
                }
            }
        }
    }

    private func selectScreenshot(window: Bool) {
        captureInProgress = true
        let wasShowingPreview = preview?.isVisible == true
        hidePreview()
        screenshotSelection = Task {
            defer {
                screenshotSelection = nil
                captureInProgress = false
            }
            do {
                if let result = try await ScreenCapture.selectScreenshot(window: window) {
                    show(.screenshot(result), on: NSScreen.atPointer)
                } else if wasShowingPreview {
                    preview?.orderFrontRegardless()
                }
            } catch is CancellationError {
                if wasShowingPreview { preview?.orderFrontRegardless() }
            } catch {
                if wasShowingPreview { preview?.orderFrontRegardless() }
                showError("Couldn’t complete the screenshot", error.localizedDescription)
            }
        }
    }

    private func receive(_ source: CaptureSource, screen: NSScreen?, copy: Bool, video: Bool) {
        if video {
            startRecording(source, screen: screen)
            return
        }

        captureInProgress = true
        Task {
            defer { captureInProgress = false }
            do {
                let result = try await ScreenCapture.capture(source)
                if copy {
                    do { try copyToClipboard(result.png) }
                    catch {
                        show(.screenshot(result), on: screen)
                        throw error
                    }
                } else {
                    show(.screenshot(result), on: screen)
                }
            } catch {
                showError("Couldn’t complete the screenshot", error.localizedDescription)
            }
        }
    }

    private func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !requestedPermission {
            requestedPermission = true
            return CGRequestScreenCaptureAccess()
        }
        let alert = NSAlert()
        alert.messageText = "Allow screen capture"
        alert.informativeText = "Enable \(appName) in Screen & System Audio Recording. If it’s already enabled after an update, turn it off and on again, then reopen the app."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    private func startRecording(_ source: CaptureSource, screen: NSScreen?) {
        let url = outputFolder.appendingPathComponent(captureFilename("Recording", extension: "mp4"))
        let recording = Recording(url: url)
        self.recording = recording
        recording.onChange = { [weak self] in self?.recordingDidChange() }
        recording.onFinish = { [weak self] result in
            guard let self else { return }
            self.recording = nil
            self.recordingDidChange()
            switch result {
            case let .success(url):
                if !quitAfterRecording {
                    Task {
                        let video = await VideoPreview.load(url)
                        self.show(.recording(video), on: screen)
                    }
                }
            case let .failure(error):
                showError("Couldn’t save the recording", error.localizedDescription)
            }
            if quitAfterRecording { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        recordingDidChange()
        Task { await recording.start(source, systemAudio: systemAudio) }
    }

    func stopRecording() {
        recording?.stop()
    }

    func showPicker(kind: CaptureKind) {
        if picker?.isVisible == true {
            if pickerKind == kind { closePicker() } else { pickerKind = kind }
            return
        }
        guard let screen = NSScreen.atPointer else { return }
        pickerKind = kind
        let width: CGFloat = 363
        let height: CGFloat = 204
        let panel = makePanel(size: CGSize(width: width, height: height))
        panel.title = "Capture Picker"
        let content = ClickThroughHostingView(rootView: PickerView(app: self))
        content.sizingOptions = []
        panel.contentView = content
        let pointer = NSEvent.mouseLocation
        let visible = screen.visibleFrame
        let x = min(max(visible.minX + 12, pointer.x - width / 2), visible.maxX - width - 12)
        let y = min(max(visible.minY + 12, pointer.y - height - 12), visible.maxY - height - 12)
        panel.setFrameOrigin(CGPoint(x: x, y: y))
        panel.onKey = { [weak self] event in self?.pickerKey(event) ?? false }
        panel.delegate = self
        picker = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func pickerKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard !event.isARepeat, modifiers.isEmpty else { return false }
        switch event.keyCode {
        case UInt16(kVK_Escape): closePicker()
        case UInt16(kVK_ANSI_S): pickerKind = .screenshot
        case UInt16(kVK_ANSI_R): pickerKind = .recording
        case UInt16(kVK_ANSI_1): selectCaptureSource(.area)
        case UInt16(kVK_ANSI_2): selectCaptureSource(.window)
        case UInt16(kVK_ANSI_3): selectCaptureSource(.fullscreen)
        default: return false
        }
        return true
    }

    func selectCaptureSource(_ action: Action) {
        if pickerKind == .recording && isRecording { return }
        begin(action, video: pickerKind == .recording)
    }

    func closePicker() {
        let panel = picker
        picker = nil
        panel?.orderOut(nil)
    }

    private func makePanel(size: CGSize) -> CapturePanel {
        let panel = CapturePanel(contentRect: CGRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private func show(_ item: PreviewItem, on screen: NSScreen?) {
        items.append(item)
        itemIndex = items.count - 1
        showPreview(on: screen)
        refreshMenu()
    }

    @objc private func reopenPreview() {
        guard currentItem != nil else { return }
        showPreview(on: NSScreen.atPointer)
        preview?.makeKey()
    }

    private func showPreview(on screen: NSScreen?) {
        let size = CGSize(width: 280, height: 211)
        let panel = preview ?? makePanel(size: size)
        if preview == nil {
            let content = ClickThroughHostingView(rootView: PreviewView(app: self))
            // An image's intrinsic size can resize the panel past the screen edge.
            content.sizingOptions = []
            panel.contentView = content
            panel.title = "Quick Preview"
            panel.onKey = { [weak self] in self?.previewKey($0) ?? false }
            preview = panel
        }
        if let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.minX + 20, y: visible.minY + 20))
        }
        panel.orderFrontRegardless()
    }

    private func previewKey(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, let pressed = Shortcut(event: event) else { return false }
        for action in Action.previewActions {
            if bindings[action]?.matches(pressed) == true {
                usePreview(action)
                return true
            }
        }
        if let copy = bindings[.copy], copy.modifiers & UInt32(optionKey) == 0,
           copy.key == pressed.key, pressed.modifiers == copy.modifiers | UInt32(optionKey) {
            usePreview(.copy, keep: true)
            return true
        }
        guard pressed.modifiers == 0 else { return false }
        switch event.keyCode {
        case UInt16(kVK_Escape): hidePreview()
        case UInt16(kVK_LeftArrow): movePreview(by: -1)
        case UInt16(kVK_RightArrow): movePreview(by: 1)
        default: return false
        }
        return true
    }

    func usePreview(_ action: Action, keep: Bool = false) {
        guard let currentItem else { return }
        if action == .dismiss {
            hidePreview()
            return
        }
        do {
            switch (action, currentItem) {
            case let (.copy, .screenshot(result)): try copyToClipboard(result.png)
            case let (.save, .screenshot(result)):
                let url = outputFolder.appendingPathComponent(result.filename)
                try result.png.write(to: url, options: .withoutOverwriting)
            case let (.copy, .recording(video)): recordingPlayer.play(video); return
            case let (.save, .recording(video)): NSWorkspace.shared.activateFileViewerSelecting([video.url]); return
            default: return
            }
            if !keep { removeCurrentPreview() }
        } catch {
            showError(action == .save ? "Couldn’t save the screenshot" : "Couldn’t copy the screenshot",
                      error.localizedDescription)
        }
    }

    func hidePreview() {
        preview?.orderOut(nil)
    }

    func removeCurrentPreview() {
        guard currentItem != nil else { return }
        items.remove(at: itemIndex)
        itemIndex = max(0, min(itemIndex, items.count - 1))
        if items.isEmpty { hidePreview() }
        refreshMenu()
    }

    func movePreview(by step: Int) {
        let next = itemIndex + step
        if items.indices.contains(next) { itemIndex = next }
    }

    private func copyToClipboard(_ png: Data) throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else { throw CaptureError.clipboard }
    }

    @objc func showSettings() {
        closePicker()
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 550, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "\(appName) Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            let content = NSHostingView(rootView: SettingsView(app: self))
            content.sizingOptions = []
            window.contentView = content
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === picker { closePicker() }
        if notification.object as? NSWindow === settingsWindow, editingShortcut != nil { finishEditing() }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputFolder
        panel.prompt = "Choose"
        guard let settingsWindow else { return }
        panel.beginSheetModal(for: settingsWindow) { [weak self] response in
            if response == .OK, let url = panel.url {
                self?.outputFolder = url
                self?.defaults.set(url.path, forKey: "outputFolder")
            }
        }
    }

    func refreshShortcuts() {
        guard editingShortcut == nil else { return }
        unavailable = shortcuts.register(bindings)
        refreshMenu()
    }

    func resetShortcuts() {
        finishEditing()
        bindings = Shortcut.defaults
        storeBindings()
        shortcutMessage = ""
        refreshShortcuts()
    }

    func recordShortcut(_ action: Action) {
        finishEditing()
        shortcutMessage = ""
        editingShortcut = action
        shortcuts.unregisterAll()
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty {
                finishEditing()
            } else if !event.isARepeat, let shortcut = Shortcut(event: event) {
                accept(shortcut, for: action)
            }
            return nil
        }
    }

    func clearShortcut(_ action: Action) {
        finishEditing()
        bindings.removeValue(forKey: action)
        shortcutMessage = ""
        storeBindings()
        refreshShortcuts()
    }

    private func accept(_ shortcut: Shortcut, for action: Action) {
        guard shortcut.canRegister else {
            shortcutMessage = "Use Command, Control, or Option, or press a function key."
            return
        }
        if let duplicate = bindings.first(where: { $0.key != action && $0.value.matches(shortcut) }) {
            shortcutMessage = "\(shortcut.glyphs) already runs \(duplicate.key.title)."
            return
        }
        var candidate = bindings
        candidate[action] = shortcut
        if shortcuts.register(candidate).contains(action) {
            shortcuts.unregisterAll()
            shortcutMessage = "\(shortcut.glyphs) is in use by macOS or another app."
            return
        }
        bindings = candidate
        finishEditing()
        shortcutMessage = ""
        storeBindings()
    }

    func finishEditing() {
        guard let shortcutMonitor else { return }
        NSEvent.removeMonitor(shortcutMonitor)
        self.shortcutMonitor = nil
        editingShortcut = nil
        shortcutMessage = ""
        refreshShortcuts()
    }

    private func storeBindings() {
        if let data = try? JSONEncoder().encode(bindings) {
            defaults.set(data, forKey: "shortcutBindings")
        }
    }

    private func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}
