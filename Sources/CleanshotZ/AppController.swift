import AppKit
import AVFoundation
import Carbon
import QuickLookUI
import SwiftUI

// The app delegate still holds most of the app. BACKLOG.md tracks splitting it up.
// swiftlint:disable file_length type_body_length
@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Cleanshot Z"

    @Published private(set) var bindings = Shortcut.defaults
    @Published private(set) var unavailable: Set<Action> = []
    /// Actions left unregistered because a macOS screenshot shortcut uses the same keys.
    @Published private(set) var systemConflicts: Set<Action> = []
    @Published private(set) var editingShortcut: Action?
    @Published private(set) var shortcutMessage = ""
    @Published private(set) var items: [PreviewItem] = []
    @Published private(set) var itemIndex = 0
    /// How many Quick Preview cards fit on the screen, newest first. Older ones wait out of sight.
    @Published private(set) var previewCapacity = 4
    /// Quick Preview folded into a tab at the screen edge.
    @Published private(set) var previewCollapsed = false
    /// How far a scroll has pulled the stack down, in points. Past `PreviewLayout.collapseDistance` it folds away.
    @Published private(set) var previewPull: CGFloat = 0
    /// How far a sideways scroll has moved the current card, in points. Toward the screen edge past
    /// `PreviewLayout.dismissDistance` it closes.
    @Published private(set) var previewSwipe: CGFloat = 0
    @Published private(set) var outputFolder: URL
    @Published private(set) var recordingPhase: Recording.Phase?
    @Published var systemAudio: Bool {
        didSet { defaults.set(systemAudio, forKey: "systemAudio") }
    }

    @Published var microphone: Bool {
        didSet { defaults.set(microphone, forKey: "microphone") }
    }

    @Published var showsCursor: Bool {
        didSet { defaults.set(showsCursor, forKey: "showsCursor") }
    }

    @Published var showsClicks: Bool {
        didSet { defaults.set(showsClicks, forKey: "showsClicks") }
    }

    @Published var compressionReduction: Double {
        didSet { defaults.set(compressionReduction, forKey: "compressionReduction") }
    }

    @Published var freezeScreen: Bool {
        didSet { defaults.set(freezeScreen, forKey: "freezeScreen") }
    }

    @Published var showMagnifier: Bool {
        didSet { defaults.set(showMagnifier, forKey: "showMagnifier") }
    }

    /// Days to keep capture history. Zero keeps it forever, -1 turns history off.
    @Published var historyRetention: Int {
        didSet {
            defaults.set(historyRetention, forKey: "historyRetention")
            history.prune(keepingDays: historyRetention)
            if historyRetention < 0 { history.clear() }
        }
    }

    /// The edits new Studio projects start with.
    @Published var studioDefaults: StudioDefaults {
        didSet { studioDefaults.save(defaults) }
    }

    /// Days to keep Studio projects after their last edit. Zero keeps them forever.
    @Published var studioRetention: Int {
        didSet {
            defaults.set(studioRetention, forKey: "studioRetention")
            pruneStudio()
        }
    }

    @Published var afterCapture: AfterCaptureSettings {
        didSet { defaults.set(try? JSONEncoder().encode(afterCapture), forKey: "afterCapture") }
    }

    @Published var previewOnRight: Bool {
        didSet {
            defaults.set(previewOnRight, forKey: "previewOnRight")
            if preview?.isVisible == true { showPreview(on: preview?.screen) }
        }
    }

    /// Seconds before Quick Preview hides itself, or zero to keep it.
    @Published var previewAutoClose: Int {
        didSet {
            defaults.set(previewAutoClose, forKey: "previewAutoClose")
            scheduleAutoClose()
        }
    }

    private var autoCloseTimer: Timer?
    /// Bumped by every `fitPreview`, so only the latest one shrinks the panel.
    private var previewFitToken = 0
    /// Ends a mouse-wheel pull, which has no gesture phases to say when it stops.
    private var wheelPullEnd: Timer?
    private enum PullAxis { case vertical, horizontal }
    private var pullAxis: PullAxis?
    let history = CaptureHistory()
    let updates = Updates()
    private var historyOverlay: HistoryOverlay?
    /// Area shape from the picker's aspect menu: "free", "fixed", or a ratio such as "16:9".
    @Published var selectionAspect: String {
        didSet { defaults.set(selectionAspect, forKey: "selectionAspect") }
    }

    @Published var fixedSize: CGSize {
        didSet { defaults.set([fixedSize.width, fixedSize.height], forKey: "fixedSize") }
    }

    /// Seconds before a screenshot is taken, 0 for none.
    @Published var selfTimer: Int {
        didSet { defaults.set(selfTimer, forKey: "selfTimer") }
    }

    @Published var hideDesktopIcons: Bool {
        didSet { defaults.set(hideDesktopIcons, forKey: "hideDesktopIcons") }
    }

    @Published var camera: Bool {
        didSet { defaults.set(camera, forKey: "camera") }
    }

    /// Seconds of countdown before a recording starts, 0 for none.
    @Published var recordingCountdown: Int {
        didSet { defaults.set(recordingCountdown, forKey: "recordingCountdown") }
    }

    @Published var fileNamePattern: String {
        didSet { defaults.set(fileNamePattern, forKey: FileNamePattern.defaultsKey) }
    }

    @Published var keystrokes: KeystrokeMode {
        didSet { defaults.set(keystrokes.rawValue, forKey: "keystrokes") }
    }

    @Published var hidesNotifications: Bool {
        didSet { defaults.set(hidesNotifications, forKey: "hidesNotifications") }
    }

    private let defaults = UserDefaults.standard
    private let shortcuts = GlobalShortcuts()
    private let recordingPlayer = RecordingPlayer()
    private var statusItem: NSStatusItem?
    private var recordingTimer: Timer?
    private var shortcutMonitor: Any?
    private var settingsWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var picker: CapturePanel?
    private var preview: CapturePanel?
    private var recordingControls: CapturePanel?
    private var recordingGuide: RecordingGuide?
    private var recordingScreen: NSScreen?
    private var cameraBubble: CameraBubble?
    private var keystrokeOverlay: KeystrokeOverlay?
    private var annotators: [AnnotateWindow] = []
    private var pins: [PinWindow] = []
    private var videoEditors: [VideoEditorWindow] = []
    private var quickLookURL: URL?
    private var selection: Selection?
    private var recording: Recording?
    /// The event log and camera file of a Studio recording in progress.
    private var studio: StudioSession?
    private var studioWindows: [StudioEditorWindow] = []
    private var captureInProgress = false
    private var quitAfterRecording = false
    /// GIFs being made from finished recordings, one after another. Quitting waits for them.
    private var gifConversion: Task<Void, Never>?

    var selectionConstraint: SelectionConstraint {
        if selectionAspect == "fixed" { return .fixed(fixedSize) }
        let parts = selectionAspect.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[1] > 0 else { return .free }
        return .ratio(parts[0] / parts[1])
    }

    var currentItem: PreviewItem? { items.indices.contains(itemIndex) ? items[itemIndex] : nil }
    var isRecording: Bool { recording != nil }
    /// Keeps the Quick Preview hover controls visible, used for demo screenshots.
    var alwaysShowPreviewControls = false
    @Published var settingsPage = SettingsPage.general
    #if DEBUG
    var demoElapsed: String?
    #endif

    var recordingHasStarted: Bool { recording?.hasRecorded ?? false }

    var recordingElapsed: String {
        #if DEBUG
        if let demoElapsed { return demoElapsed }
        #endif
        return (recording?.elapsed ?? .zero).formatted(.time(pattern: .minuteSecond))
    }

    override init() {
        outputFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        systemAudio = UserDefaults.standard.bool(forKey: "systemAudio")
        microphone = UserDefaults.standard.bool(forKey: "microphone")
        showsCursor = UserDefaults.standard.object(forKey: "showsCursor") as? Bool ?? true
        showsClicks = UserDefaults.standard.bool(forKey: "showsClicks")
        compressionReduction = UserDefaults.standard.object(forKey: "compressionReduction") as? Double ?? 0.5
        recordingCountdown = UserDefaults.standard.integer(forKey: "recordingCountdown")
        fileNamePattern = FileNamePattern.current
        keystrokes = UserDefaults.standard.string(forKey: "keystrokes").flatMap(KeystrokeMode.init) ?? .off
        hidesNotifications = UserDefaults.standard.object(forKey: "hidesNotifications") as? Bool ?? true
        camera = UserDefaults.standard.bool(forKey: "camera")
        selfTimer = UserDefaults.standard.integer(forKey: "selfTimer")
        hideDesktopIcons = UserDefaults.standard.bool(forKey: "hideDesktopIcons")
        freezeScreen = UserDefaults.standard.bool(forKey: "freezeScreen")
        showMagnifier = UserDefaults.standard.object(forKey: "showMagnifier") as? Bool ?? false
        historyRetention = UserDefaults.standard.object(forKey: "historyRetention") as? Int ?? 30
        studioRetention = UserDefaults.standard.object(forKey: "studioRetention") as? Int ?? 7
        studioDefaults = StudioDefaults.load()
        afterCapture = UserDefaults.standard.data(forKey: "afterCapture")
            .flatMap { try? JSONDecoder().decode(AfterCaptureSettings.self, from: $0) } ?? AfterCaptureSettings()
        previewOnRight = UserDefaults.standard.bool(forKey: "previewOnRight")
        previewAutoClose = UserDefaults.standard.integer(forKey: "previewAutoClose")
        selectionAspect = UserDefaults.standard.string(forKey: "selectionAspect") ?? "free"
        let fixed = UserDefaults.standard.array(forKey: "fixedSize") as? [Double] ?? [800, 600]
        fixedSize = CGSize(width: fixed.first ?? 800, height: fixed.last ?? 600)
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
        history.prune(keepingDays: historyRetention)
        pruneStudio()
        refreshShortcuts()
        // Turning the macOS shortcuts off in System Settings frees the keys, so check again when the user comes back.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, SystemScreenshotShortcuts.conflicts(with: self.bindings) != self.systemConflicts else { return }
                self.refreshShortcuts()
            }
        }
        // Once, and only for a new install: a Mac that already allows screen capture has used the app before.
        // Granting Screen Recording makes macOS quit and reopen the app, so a guide still open then comes back.
        if defaults.bool(forKey: "setupGuideOpen"), Bundle.main.bundleURL.pathExtension == "app" {
            DispatchQueue.main.async { [weak self] in self?.showSetupGuide() }
        } else if !defaults.bool(forKey: "setupGuideShown"), Bundle.main.bundleURL.pathExtension == "app",
                  !CGPreflightScreenCaptureAccess() {
            // The guide covers the macOS shortcut conflict too, so the launch alert waits for the next start.
            defaults.set(true, forKey: "setupGuideShown")
            DispatchQueue.main.async { [weak self] in self?.showSetupGuide() }
        } else if !systemConflicts.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.offerToTurnOffSystemShortcuts() }
        }
        #if DEBUG
        if let demo = ProcessInfo.processInfo.environment["CLEANSHOTZ_DEMO"] { showDemo(demo) }
        #endif
    }

    #if DEBUG
    /// Opens one UI state with sample content so it can be screenshotted.
    /// HUD states render in a normal window over a backdrop, since floating panels aren't drawn
    /// while macOS shows Mission Control or another Space.
    /// CLEANSHOTZ_DEMO: picker, selection, recording-options, scrolling-options, countdown, toast, recording,
    /// preview, preview-hover, preview-collapsed, preview-pull, preview-swipe, annotate, annotate-crop, annotate-background, history, pin, color-picker,
    /// video-editor, setup or settings[-<page>].
    /// CLEANSHOTZ_DEMO_IMAGES: colon-separated PNG paths for the preview, annotate, history and pin states.
    /// CLEANSHOTZ_DEMO_VIDEO: video path for the video-editor state.
    /// CLEANSHOTZ_DEMO_OUT: PNG path that receives an off-screen render of each window.
    /// CLEANSHOTZ_DEMO_BACKDROP: image path drawn behind HUD states.
    /// One case per demo state, so it grows with the states. Debug builds only.
    private func showDemo(_ demo: String) { // swiftlint:disable:this cyclomatic_complexity function_body_length
        let env = ProcessInfo.processInfo.environment
        let backdrop = env["CLEANSHOTZ_DEMO_BACKDROP"].flatMap { NSImage(contentsOfFile: $0) }
        switch demo {
        case "picker":
            showStage(size: CGSize(width: 1080, height: 220), backdrop: backdrop) {
                PickerView(app: self).frame(width: 1040, height: 130)
            }
        case "selection":
            guard let screen = NSScreen.main, let id = screen.displayID, let backdrop,
                  let image = backdrop.cgImage(forProposedRect: nil, context: nil, hints: nil) else { break }
            let size = CGSize(width: 900, height: 560)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.title = "Demo Stage"
            window.isReleasedWhenClosed = false
            let view = SelectionView(screen: screen, displayID: id, mode: .area,
                                     options: SelectionOptions(purpose: .screenshot, freeze: true, magnifier: true))
            view.frame = CGRect(origin: .zero, size: size)
            view.snapshot = image
            view.demoPointer = CGPoint(x: 360, y: 210)
            window.contentView = view
            window.center()
            window.makeKeyAndOrderFront(nil)
        case "recording-options", "scrolling-options":
            let model = ConfirmModel()
            model.purpose = demo == "recording-options" ? .recording : .scrolling
            model.size = CGSize(width: 960, height: 393)
            model.scale = 2
            microphone = true
            systemAudio = true
            showStage(size: CGSize(width: 520, height: 360), backdrop: backdrop) {
                RecordingOptionsView(app: self, model: model).frame(width: RecordingOptionsView.size.width, height: RecordingOptionsView.size.height)
            }
        case "countdown":
            let model = CountdownModel(total: 3)
            model.remaining = 3
            model.progress = 0.3
            showStage(size: CGSize(width: 420, height: 320), backdrop: backdrop) {
                CountdownView(model: model).frame(width: 240, height: 260)
            }
        case "toast":
            showStage(size: CGSize(width: 480, height: 160), backdrop: backdrop) {
                ToastView(symbol: "text.viewfinder", title: "Text copied", detail: "Ship the capture history before Friday")
                    .frame(width: 440, height: 100)
            }
        case "recording":
            demoElapsed = "1:24"
            recordingPhase = .recording
            showStage(size: CGSize(width: 480, height: 180), backdrop: backdrop) {
                RecordingControlsView(app: self).frame(width: 300, height: 84)
            }
        case "preview", "preview-hover", "preview-collapsed", "preview-pull", "preview-swipe":
            alwaysShowPreviewControls = demo == "preview-hover"
            previewCollapsed = demo == "preview-collapsed"
            if demo == "preview-pull" { previewPull = 70 }
            if demo == "preview-swipe" { previewSwipe = -60 }
            for path in env["CLEANSHOTZ_DEMO_IMAGES"]?.split(separator: ":") ?? [] {
                if let data = FileManager.default.contents(atPath: String(path)), let result = try? CaptureResult(png: data) {
                    items.append(.screenshot(result))
                }
            }
            itemIndex = max(0, items.count - 1)
            previewCapacity = 3
            let size = previewSize
            showStage(size: CGSize(width: 640, height: 560), backdrop: backdrop, alignment: .bottomLeading) {
                PreviewView(app: self).frame(width: size.width, height: size.height).padding(10)
            }
        case "annotate", "annotate-crop", "annotate-background":
            guard let path = env["CLEANSHOTZ_DEMO_IMAGES"]?.split(separator: ":").last,
                  let data = FileManager.default.contents(atPath: String(path)),
                  let result = try? CaptureResult(png: data) else { break }
            items.append(.screenshot(result))
            annotate(result)
            guard let document = annotators.last?.document else { break }
            let red = AnnotationDocument.palette[1], width = document.width
            for shape: Annotation.Shape in [
                .rectangle(CGRect(x: 120, y: 120, width: 520, height: 300), filled: false),
                .arrow(CGPoint(x: 1050, y: 640), CGPoint(x: 680, y: 400)),
                .text("Ship this", CGPoint(x: 1000, y: 650)),
                .counter(1, CGPoint(x: 120, y: 120)),
                .counter(2, CGPoint(x: 1300, y: 300)),
                .pixelate(CGRect(x: 1180, y: 760, width: 300, height: 160)),
            ] {
                document.add(Annotation(shape: shape, color: red, width: width))
            }
            document.add(Annotation(shape: .highlighter([CGPoint(x: 160, y: 820), CGPoint(x: 900, y: 820)]),
                                    color: AnnotationDocument.palette[3], width: width))
            document.add(Annotation(shape: .ellipse(CGRect(x: 1220, y: 80, width: 260, height: 160)),
                                    color: AnnotationDocument.palette[6], width: width))
            document.tool = .arrow
            if demo == "annotate-background" {
                document.add(Annotation(shape: .blur(CGRect(x: 160, y: 500, width: 420, height: 120)), color: red, width: width))
                document.add(Annotation(shape: .spotlight(CGRect(x: 700, y: 120, width: 420, height: 260)), color: red, width: width))
                document.background = BackgroundStyle()
                document.showsBackgroundPanel = true
            }
            if demo == "annotate-crop" {
                document.tool = .crop
                document.cropDraft = CGRect(x: 80, y: 60, width: 1000, height: 640)
            }
        case "history":
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("demo-history-\(UUID().uuidString)")
            let demoHistory = CaptureHistory(folder: folder)
            for path in env["CLEANSHOTZ_DEMO_IMAGES"]?.split(separator: ":") ?? [] {
                if let data = FileManager.default.contents(atPath: String(path)), let result = try? CaptureResult(png: data) {
                    demoHistory.add(.screenshot(result))
                }
            }
            let overlay = HistoryOverlay(history: demoHistory, on: NSScreen.main)
            overlay.model.move(by: 1)
            historyOverlay = overlay
            overlay.show()
        case "pin":
            guard let path = env["CLEANSHOTZ_DEMO_IMAGES"]?.split(separator: ":").last,
                  let data = FileManager.default.contents(atPath: String(path)),
                  let result = try? CaptureResult(png: data) else { break }
            pin(result, on: NSScreen.main)
        case "color-picker":
            guard let image = CGContext(
                data: nil,
                width: 4,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage() else { break }
            let document = AnnotationDocument(image: image)
            document.setColor(AnnotationDocument.palette[6])
            showStage(size: CGSize(width: 420, height: 520), backdrop: nil) {
                ColorPickerView(document: document, expanded: true)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
            }
        case "setup":
            showSetupGuide()
        case "video-editor":
            guard let path = env["CLEANSHOTZ_DEMO_VIDEO"] else { break }
            Task { @MainActor in
                let video = await VideoPreview.load(URL(fileURLWithPath: path))
                items.append(.recording(video))
                editVideo(video)
                guard let model = videoEditors.last?.model else { return }
                try? await Task.sleep(for: .milliseconds(400))
                model.setStart(model.duration * 0.12)
                model.setEnd(model.duration * 0.8)
                model.seek(to: model.duration * 0.4)
                model.compresses = true
                model.halfResolution = true
            }
        default:
            if demo.hasPrefix("settings") {
                let name = demo.split(separator: "-", maxSplits: 1).dropFirst().first.map(String.init)
                settingsPage = SettingsPage.allCases.first { name == "\($0)" } ?? .general
                showSettings()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            for window in NSApp.windows where window.isVisible && window.windowNumber < 1 << 31 {
                // Off-screen render, for when the screen is locked and window capture is unavailable.
                if let out = env["CLEANSHOTZ_DEMO_OUT"], let view = window.contentView?.superview ?? window.contentView,
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
            }
        }
    }

    private func showStage(size: CGSize, backdrop: NSImage?, alignment: Alignment = .center,
                           @ViewBuilder content: () -> some View) {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "Demo Stage"
        window.isReleasedWhenClosed = false
        let stage = content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background {
                if let backdrop {
                    Image(nsImage: backdrop).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipped()
        let host = NSHostingView(rootView: stage)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }
    #endif

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    /// Runs `cleanshotz://` links, such as `cleanshotz://capture-area`. Opening one also starts the app if it's closed.
    func application(_ application: NSApplication, open urls: [URL]) {
        // On a cold start this can arrive before launch finishes, so wait until the shortcuts and menu are set up.
        DispatchQueue.main.async { [weak self] in
            for url in urls {
                guard let action = Action(url: url) else {
                    NSLog("Cleanshot Z ignored an unknown link: \(url.absoluteString)")
                    continue
                }
                self?.perform(action)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        CrashRelaunch.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let recording {
            quitAfterRecording = true
            recording.stop()
            return .terminateLater
        }
        guard gifConversion != nil else { return .terminateNow }
        quitAfterRecording = true
        finishQuit()
        return .terminateLater
    }

    /// Lets a deferred quit go ahead once every GIF still being made is written or its video kept.
    private func finishQuit() {
        guard quitAfterRecording else { return }
        Task {
            await gifConversion?.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        selection?.complete(nil)
    }

    private func refreshMenu() {
        updateStatusItem()
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let recordingPhase {
            let title: String = switch recordingPhase {
            case .starting: recordingHasStarted ? "Stop Recording" : "Cancel Recording"
            case .recording, .paused: "Stop Recording"
            case .stopping: "Saving Recording…"
            }
            let stop = menuItem(for: .record, title: title)
            stop.isEnabled = recordingPhase != .stopping
            menu.addItem(stop)
            let paused = recordingPhase == .paused
            menu.addItem(actionItem(paused ? "Resume Recording" : "Pause Recording", symbol: paused ? "play.fill" : "pause.fill",
                                    enabled: recordingPhase == .recording || paused,
                                    action: paused ? #selector(resumeRecording) : #selector(pauseRecording)))
            menu.addItem(actionItem("Restart Recording", symbol: "arrow.counterclockwise",
                                    enabled: recordingPhase == .recording || paused, action: #selector(restartRecording)))
            menu.addItem(actionItem("Delete Recording", symbol: "trash", enabled: recordingPhase != .stopping,
                                    action: #selector(deleteRecording)))
            menu.addItem(.separator())
        }

        for action in [.picker] + Action.captureSources + [.previousArea, .scrolling, .ocr] {
            menu.addItem(menuItem(for: action))
        }
        if recordingPhase == nil {
            menu.addItem(.separator())
            menu.addItem(menuItem(for: .record))
            menu.addItem(menuItem(for: .recordStudio))
        }

        menu.addItem(.separator())
        let recent = menuItem(for: .showPreview, title: items.count > 1 ? "Show Quick Preview (\(items.count))" : nil)
        recent.isEnabled = currentItem != nil
        menu.addItem(recent)
        // ⌘Z opens history while the menu is open, like ⌘, for Settings. A global shortcut set for history
        // takes the item's label, and a hidden copy keeps ⌘Z working.
        let history = menuItem(for: .history)
        menu.addItem(history)
        let menuHistory = history.keyEquivalent.isEmpty ? history : menuItem(for: .history)
        menuHistory.keyEquivalent = "z"
        menuHistory.keyEquivalentModifierMask = .command
        if menuHistory !== history {
            menuHistory.isHidden = true
            menuHistory.allowsKeyEquivalentWhenHidden = true
            menu.addItem(menuHistory)
        }

        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings as () -> Void), keyEquivalent: ",")
        settings.target = self
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        if updates.isAvailable {
            menu.addItem(actionItem("Check for Updates…", symbol: "arrow.triangle.2.circlepath", action: #selector(checkForUpdates)))
        }
        let quit = NSMenuItem(title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    private func actionItem(_ title: String, symbol: String, enabled: Bool = true, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isEnabled = enabled
        return item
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
        guard let button = statusItem?.button else { return }
        button.image = recording == nil ? MenuBarIcon.idle : MenuBarIcon.recording
        button.imagePosition = .imageLeading
        button.contentTintColor = recording == nil ? nil : .systemRed
        button.toolTip = recording == nil ? appName : "\(appName) is recording"
        updateRecordingTime()
    }

    private func updateRecordingTime() {
        let elapsed = recording.flatMap { $0.hasRecorded ? $0.elapsed : nil }
        let title = elapsed?.formatted(.time(pattern: .minuteSecond)) ?? ""
        statusItem?.button?.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]
        )
    }

    private func recordingDidChange() {
        recordingPhase = recording?.phase
        studio?.recordingChanged(to: recording?.phase)
        recordingTimer?.invalidate()
        recordingTimer = nil
        if recordingPhase == .recording {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRecordingTime() }
            }
            RunLoop.main.add(timer, forMode: .common)
            recordingTimer = timer
        }
        updateRecordingControls()
        refreshMenu()
    }

    /// Floating stop button and timer, shown at the bottom of the recorded screen.
    /// Display recordings exclude this app, so it never appears in the video.
    private func updateRecordingControls() {
        guard recordingPhase != nil else {
            recordingControls?.orderOut(nil)
            recordingControls = nil
            recordingGuide?.close()
            recordingGuide = nil
            return
        }
        if recordingControls != nil { return }
        let size = CGSize(width: 300, height: 84)
        let panel = CapturePanel.overlay(CGRect(origin: .zero, size: size), title: "Recording Controls")
        let content = FirstMouseHostingView(rootView: RecordingControlsView(app: self))
        content.sizingOptions = []
        panel.contentView = content
        if let visible = (recordingScreen ?? NSScreen.atPointer)?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 8))
        }
        recordingControls = panel
        panel.fadeIn()
    }

    @objc private func menuCapture(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = Action(rawValue: raw) else { return }
        Task { @MainActor in perform(action) }
    }

    private func perform(_ action: Action) {
        if action == .record || action == .recordStudio, let recording {
            recording.stop()
            return
        }
        if let selection {
            selection.complete(nil)
            return
        }
        guard !captureInProgress else { return }
        switch action {
        case .picker: showPicker()
        case .record: begin(.area, purpose: .recording)
        case .recordStudio:
            begin(.area, purpose: .recording)
            confirmModel.primary = .studio
        case .previousArea: capturePreviousArea()
        case .ocr: begin(.area, purpose: .ocr)
        case .scrolling: begin(.area, purpose: .scrolling)
        case .showPreview:
            closePicker()
            reopenPreview()
        case .history: toggleHistory()
        case .area, .window, .fullscreen: begin(action)
        default: break
        }
    }

    /// Starts a capture. Area and window choices open the selection overlay first.
    func begin(_ action: Action, purpose: CapturePurpose = .screenshot, coverReady: Bool = false) {
        closePicker()
        guard !captureInProgress, selection == nil, purpose != .recording || recording == nil, checkPermission() else { return }
        // The Studio shortcut sets this again right after.
        confirmModel.primary = .video
        if hideDesktopIcons, !coverReady, !desktopCover.isShown {
            captureInProgress = true
            Task {
                await desktopCover.show()
                captureInProgress = false
                begin(action, purpose: purpose, coverReady: true)
            }
            return
        }
        if action == .fullscreen {
            guard let screen = NSScreen.atPointer, let display = screen.displayID else {
                showError("Couldn’t capture the display", CaptureError.noDisplay.localizedDescription)
                return
            }
            finishSelection(SelectionResult(source: .display(display, nil), screen: screen, copy: false, area: nil, frozen: nil),
                            purpose: purpose)
            return
        }

        var options = SelectionOptions(purpose: purpose)
        options.constraint = purpose == .screenshot || purpose == .recording ? selectionConstraint : .free
        options.freeze = freezeScreen && (purpose == .ocr || (purpose == .screenshot && selfTimer == 0))
        options.magnifier = showMagnifier
        let selection = Selection(mode: action == .window ? .window : .area, options: options)
        self.selection = selection
        let restorePreview = preview?.isVisible == true
        let previewScreen = preview?.screen
        if restorePreview { preview?.orderOut(nil) }
        selection.onFinish = { [weak self] result in
            guard let self else { return }
            self.selection = nil
            hideConfirmPanel()
            // Placed again from scratch, since a slide-out may have been cut off halfway. Skipped once the last card is gone.
            // It fades back in place: it only stepped aside, and a slide would still be running when the new capture arrives.
            if restorePreview, currentItem != nil { showPreview(on: previewScreen, expand: false, slide: false) }
            if let result { finishSelection(result, purpose: purpose) } else { releaseDesktopCover() }
        }
        if purpose == .recording || purpose == .scrolling {
            selection.onConfirm = { [weak self, weak selection] result in
                guard let self, let selection else { return }
                showConfirmPanel(for: result, selection: selection, purpose: purpose)
            }
            selection.onSubmit = { [weak self, weak selection] modifiers in
                guard let self, let selection else { return }
                submitRecording(RecordingFormat(modifiers: modifiers, primary: confirmModel.primary), selection: selection)
            }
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

    private func finishSelection(_ result: SelectionResult, purpose: CapturePurpose) {
        if let area = result.area, let display = result.screen.displayID,
           area.size != result.screen.frame.size, purpose == .screenshot || purpose == .recording {
            lastArea = (display, area)
        }
        switch purpose {
        case .screenshot: captureScreenshot(result)
        case .recording:
            startRecording(result.source, screen: result.screen, format: nextRecordingFormat)
            nextRecordingFormat = .video
        case .ocr: recognizeText(result)
        case .scrolling: startScrolling(result)
        }
    }

    private func captureScreenshot(_ result: SelectionResult) {
        captureInProgress = true
        Task {
            defer {
                captureInProgress = false
                releaseDesktopCover()
            }
            guard await countdown(selfTimer, on: result.screen) else { return }
            do {
                let capture = if let frozen = result.frozen {
                    try CaptureResult(frozen)
                } else {
                    try await ScreenCapture.capture(result.source)
                }
                if result.copy {
                    do { try capture.copyToPasteboard() }
                    catch {
                        show(.screenshot(capture), on: result.screen)
                        throw error
                    }
                } else {
                    show(.screenshot(capture), on: result.screen)
                }
            } catch {
                showError("Couldn’t complete the screenshot", error.localizedDescription)
            }
        }
    }

    // MARK: Text and scrolling captures

    private func recognizeText(_ result: SelectionResult) {
        captureInProgress = true
        Task {
            defer {
                captureInProgress = false
                releaseDesktopCover()
            }
            do {
                let image = if let frozen = result.frozen { frozen } else { try await ScreenCapture.image(result.source) }
                let text = try await TextRecognizer.recognize(image).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    showToast(symbol: "text.viewfinder", title: "No text found", detail: "Try selecting a larger area.")
                    return
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                let lines = text.split(separator: "\n")
                showToast(symbol: "text.viewfinder", title: lines.count > 1 ? "Copied \(lines.count) lines of text" : "Text copied",
                          detail: lines.first.map(String.init))
            } catch {
                showError("Couldn’t read the text", error.localizedDescription)
            }
        }
    }

    private var scrollingCapture: ScrollingCapture?

    private func startScrolling(_ result: SelectionResult) {
        guard case let .display(display, area?) = result.source else { return }
        let session = ScrollingCapture(display: display, area: area, screen: result.screen)
        scrollingCapture = session
        captureInProgress = true
        session.onFinish = { [weak self] image in
            guard let self else { return }
            scrollingCapture = nil
            captureInProgress = false
            releaseDesktopCover()
            guard let image else { return }
            do { try show(.screenshot(CaptureResult(image)), on: result.screen) }
            catch { showError("Couldn’t complete the scrolling capture", error.localizedDescription) }
        }
        session.start()
    }

    // MARK: Desktop icons

    private let desktopCover = DesktopCover()

    /// Removes the desktop icon covers once nothing is being captured.
    private func releaseDesktopCover() {
        guard recording == nil, selection == nil, scrollingCapture == nil else { return }
        desktopCover.hide()
    }

    // MARK: Confirmed area panel

    private let confirmModel = ConfirmModel()
    private var confirmPanel: CapturePanel?
    private var nextRecordingFormat: RecordingFormat = .video

    private func submitRecording(_ format: RecordingFormat, selection: Selection) {
        guard let result = selection.confirmed else { return }
        nextRecordingFormat = format
        selection.complete(result)
    }

    /// Shows the recording options (or scrolling start) under the confirmed area, above the overlay.
    private func showConfirmPanel(for result: SelectionResult?, selection: Selection, purpose: CapturePurpose) {
        guard let result else {
            confirmPanel?.orderOut(nil)
            return
        }
        let frame = selection.confirmedFrame
        confirmModel.purpose = purpose
        confirmModel.size = frame.size
        confirmModel.scale = result.screen.backingScaleFactor
        confirmModel.isWindow = result.area == nil
        confirmModel.onSubmit = { [weak self, weak selection] format in
            guard let selection else { return }
            self?.submitRecording(format, selection: selection)
        }
        confirmModel.onResize = { [weak selection] size in selection?.resizeConfirmed(to: size) }
        confirmModel.onWholeScreen = { [weak selection] in selection?.confirmWholeScreen() }

        let size = RecordingOptionsView.size
        let panel = confirmPanel ?? CapturePanel.overlay(CGRect(origin: .zero, size: size), title: "Recording Options",
                                                         level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
        if confirmPanel == nil {
            let content = FirstMouseHostingView(rootView: RecordingOptionsView(app: self, model: confirmModel))
            content.sizingOptions = []
            panel.contentView = content
            confirmPanel = panel
        }
        panel.onKey = { [weak selection] event in
            switch Int(event.keyCode) {
            case kVK_Escape: selection?.complete(nil)
            case kVK_Return, kVK_ANSI_KeypadEnter: selection?.submit(modifiers: event.modifierFlags)
            default: return false
            }
            return true
        }
        // Below the area, else above it, else inside its bottom edge. The panel has 26pt of shadow margin.
        let visible = result.screen.visibleFrame
        var origin = CGPoint(x: frame.midX - size.width / 2, y: frame.minY - size.height + 14)
        if origin.y < visible.minY {
            origin.y = frame.maxY - 14
            if origin.y + size.height > visible.maxY { origin.y = frame.minY + 10 }
        }
        origin.x = min(max(origin.x, visible.minX - 20), visible.maxX - size.width + 20)
        panel.setFrameOrigin(origin)
        if !panel.isVisible { panel.fadeIn() }
    }

    private func hideConfirmPanel() {
        confirmPanel?.orderOut(nil)
    }

    /// Reads a GIF from disk as a Quick Preview item.
    private func loadGIF(_ url: URL) throws -> CaptureResult {
        var result = try CaptureResult(data: Data(contentsOf: url), type: .gif, filename: url.lastPathComponent)
        result.fileURL = url
        return result
    }

    // MARK: Previous area

    /// The last area chosen for a screenshot or recording, in display points.
    private(set) var lastArea: (display: CGDirectDisplayID, rect: CGRect)? {
        get {
            guard let values = defaults.array(forKey: "lastArea") as? [Double], values.count == 5 else { return nil }
            return (CGDirectDisplayID(values[0]), CGRect(x: values[1], y: values[2], width: values[3], height: values[4]))
        }
        set {
            objectWillChange.send()
            guard let newValue else { defaults.removeObject(forKey: "lastArea"); return }
            let rect = newValue.rect
            defaults.set([Double(newValue.display), rect.minX, rect.minY, rect.width, rect.height], forKey: "lastArea")
        }
    }

    func capturePreviousArea() {
        closePicker()
        guard let lastArea, let screen = NSScreen.screens.first(where: { $0.displayID == lastArea.display }) else {
            showToast(symbol: "viewfinder", title: "No previous area yet", detail: "Capture an area first.")
            return
        }
        guard !captureInProgress, selection == nil, checkPermission() else { return }
        captureScreenshot(SelectionResult(source: .display(lastArea.display, lastArea.rect), screen: screen, copy: false,
                                          area: lastArea.rect, frozen: nil))
    }

    // MARK: Toast

    private var toast: CapturePanel?
    private var toastTask: Task<Void, Never>?

    /// A short notice near the bottom of the screen that fades out on its own.
    /// Says where a saved capture went, by folder and file name.
    func showSavedToast(_ url: URL) {
        let folder = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path)
        showToast(symbol: "checkmark.circle.fill", title: "Saved to \(folder)", detail: url.lastPathComponent)
    }

    func showToast(symbol: String, title: String, detail: String? = nil) {
        toastTask?.cancel()
        toast?.orderOut(nil)
        let size = CGSize(width: 420, height: 100)
        let panel = CapturePanel.overlay(CGRect(origin: .zero, size: size), title: "Notice", level: .screenSaver)
        panel.ignoresMouseEvents = true
        let content = NSHostingView(rootView: ToastView(symbol: symbol, title: title, detail: detail))
        content.sizingOptions = []
        panel.contentView = content
        if let visible = NSScreen.atPointer?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 60))
        }
        panel.fadeIn()
        toast = panel
        toastTask = Task { [weak panel] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let panel else { return }
            panel.fadeOut()
        }
    }

    private func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        // The first time, the macOS prompt explains it and links to System Settings.
        if !ScreenAccess.wasRequested {
            ScreenAccess.request()
            return false
        }
        // An app only sees a new Screen Recording permission after it reopens, so offer that too.
        offerPrivacySettings("Allow screen capture", """
        Enable \(appName) in Screen & System Audio Recording, then quit and reopen it. \
        If it’s already enabled after an update, turn it off and on again, then reopen.
        """, pane: "Privacy_ScreenCapture", dismiss: "Later", reopen: true)
        return false
    }

    private func startRecording(_ source: CaptureSource, screen: NSScreen?, format: RecordingFormat = .video) {
        let filename = captureFilename("Recording", extension: "mp4")
        // A Studio recording saves its raw screen into a new project folder.
        var project: URL?
        if format == .studio {
            do {
                project = try StudioLibrary.newProject()
            } catch {
                releaseDesktopCover()
                showSaveError("Couldn’t start the Studio recording", error)
                return
            }
        }
        // A GIF records to a temporary video first, then converts it when the recording stops.
        let folder = format == .gif ? FileManager.default.temporaryDirectory : outputFolder
        let url = project.map(StudioLibrary.screen) ?? availableFile(filename, in: folder)
        let options = RecordingOptions(systemAudio: systemAudio && format != .gif, microphone: microphone && format != .gif,
                                       showsCursor: showsCursor, showsClicks: showsClicks,
                                       hidesNotifications: hidesNotifications, studio: format == .studio)
        captureInProgress = true
        Task { [self] in
            var options = options
            if options.microphone, await !deviceAllowed(.audio) { options.microphone = false }
            // Studio records the camera to its own file, so the bubble stays out of the screen recording.
            if camera, await deviceAllowed(.video) { showCamera(in: recordingArea(source, screen: screen), inCapture: project == nil) }
            if project == nil, keystrokes != .off, case .display = source { showKeystrokes(in: recordingArea(source, screen: screen)) }
            let proceed = await countdown(recordingCountdown, on: screen)
            captureInProgress = false
            guard proceed, recording == nil else {
                closeCamera()
                closeKeystrokes()
                releaseDesktopCover()
                if let project { try? FileManager.default.removeItem(at: project) }
                return
            }
            let recording = Recording(url: url, source: source, options: options)
            self.recording = recording
            recordingScreen = screen
            recordingGuide = RecordingGuide(source: source, screen: screen)
            recordingGuide?.show()
            var session: StudioSession?
            if let project {
                let (target, size) = studioTarget(source, screen: screen)
                session = StudioSession(project: project, name: (filename as NSString).deletingPathExtension, target: target,
                                        size: size, scale: (screen ?? NSScreen.atPointer)?.backingScaleFactor ?? 2)
            }
            studio = session
            recording.onChange = { [weak self] in self?.recordingDidChange() }
            recording.onFinish = { [weak self, weak recording] result in
                guard let self else { return }
                let clock = recording?.clock
                self.recording = nil
                if let session {
                    studio = nil
                    finishStudio(session, result: result, clock: clock, on: screen)
                    return
                }
                closeCamera()
                closeKeystrokes()
                releaseDesktopCover()
                recordingDidChange()
                switch result {
                case let .success(url) where format == .gif:
                    makeGIF(from: url, on: screen)
                case let .success(url):
                    if !quitAfterRecording {
                        Task {
                            let video = await VideoPreview.load(url)
                            self.show(.recording(video), on: screen)
                        }
                    }
                case let .failure(error):
                    showSaveError("Couldn’t save the recording", error)
                case nil:
                    break
                }
                finishQuit()
            }
            session?.start(camera: cameraBubble)
            recordingDidChange()
            await recording.start()
        }
    }

    /// The recorded area for Studio's event log, in global points from the top-left of the main display, and its size.
    private func studioTarget(_ source: CaptureSource, screen: NSScreen?) -> (StudioEventRecorder.Target, CGSize) {
        switch source {
        case let .display(_, region):
            let frame = (screen ?? NSScreen.atPointer)?.frame ?? .zero
            let area = region.map {
                CGRect(x: frame.minX + $0.minX, y: frame.maxY - $0.maxY, width: $0.width, height: $0.height)
            } ?? frame
            return (.area(StudioEventRecorder.globalTopLeft(area)), area.size)
        case let .window(window):
            return (.window(window.windowID), window.frame.size)
        }
    }

    /// Saves the event log and camera next to the screen file, then shows the recording in Quick Access.
    private func finishStudio(_ session: StudioSession, result: Result<URL, Error>?, clock: StudioClock?, on screen: NSScreen?) {
        Task {
            await session.stopInputs()
            closeCamera()
            releaseDesktopCover()
            recordingDidChange()
            defer { finishQuit() }
            switch result {
            case let .success(url):
                var video = await VideoPreview.load(url)
                do {
                    try session.save(clock: clock ?? StudioClock(segments: []), thumbnail: video.thumbnail)
                } catch {
                    // The screen file is fine without its events, so the project is kept.
                    showSaveError("Couldn’t save the Studio events", error)
                }
                if !quitAfterRecording, let rendered = await renderStudio(session.project, name: session.name) {
                    video = await VideoPreview.load(rendered)
                    StudioLibrary.saveThumbnail(video.thumbnail, in: session.project)
                }
                video.project = session.project
                if quitAfterRecording {
                    history.add(.recording(video))
                } else {
                    show(.recording(video), on: screen)
                }
            case let .failure(error):
                session.discard()
                showSaveError("Couldn’t save the recording", error)
            case nil:
                session.discard()
            }
        }
    }

    /// Renders a new Studio recording with the default edits into the capture folder, so Quick Access can share
    /// it right away. Returns nil when that fails, and Quick Access shows the raw recording instead.
    private func renderStudio(_ project: URL, name: String) async -> URL? {
        showToast(symbol: "sparkles.tv", title: "Rendering Studio recording…")
        do {
            let assets = try await StudioAssets.load(project)
            var document = (try? StudioLibrary.loadProject(project)) ?? StudioDefaults.load().project(name: name, created: .now)
            document.addAutoZooms(events: assets.events, duration: assets.duration)
            try? StudioLibrary.save(document, to: StudioLibrary.document(project))
            // Quick Access shares a video, whatever the project exports by default.
            document.export.format = .mp4
            let url = availableFile("\(name).mp4", in: outputFolder)
            try await StudioExporter.export(document, assets: assets, to: url)
            return url
        } catch {
            showError("Couldn’t render the Studio recording", "\(error.localizedDescription) Quick Access shows the raw recording instead.")
            return nil
        }
    }

    /// Opens a Studio project, or brings its window forward when it's already open.
    func openStudio(_ project: URL) {
        guard FileManager.default.fileExists(atPath: StudioLibrary.screen(project).path) else {
            showError("Couldn’t open the Studio recording", "Its project isn’t there anymore.")
            return
        }
        if let open = studioWindows.first(where: { $0.project == project }) {
            open.show()
            return
        }
        let name = (try? StudioLibrary.loadProject(project))?.name ?? "Studio Recording"
        let window = StudioEditorWindow(project: project) { [weak self] fileExtension in
            guard let self else { return FileManager.default.temporaryDirectory.appendingPathComponent("\(name).\(fileExtension)") }
            return availableFile("\(name).\(fileExtension)", in: outputFolder)
        }
        window.onClose = { [weak self, weak window] in self?.studioWindows.removeAll { $0 === window } }
        window.onExport = { [weak self] url in self?.showStudioExport(url, project: project) }
        studioWindows.append(window)
        window.show()
    }

    /// Shows a Studio export in Quick Access in place of earlier ones from the same project.
    private func showStudioExport(_ url: URL, project: URL) {
        Task {
            var video = await VideoPreview.load(url)
            video.project = project
            StudioLibrary.saveThumbnail(video.thumbnail, in: project)
            items.removeAll { if case let .recording(item) = $0 { item.project == project } else { false } }
            itemIndex = max(0, min(itemIndex, items.count - 1))
            show(.recording(video), on: NSScreen.atPointer, record: false)
        }
    }

    /// Projects that must not be pruned: the ones open in Studio and the one being recorded.
    private var openProjects: Set<String> {
        Set(studioWindows.map(\.project.path) + [studio?.project.path].compactMap { $0 })
    }

    private func pruneStudio() {
        history.pruneStudio(keepingDays: studioRetention, keeping: openProjects)
        objectWillChange.send()
    }

    func confirmClearStudio() {
        let alert = NSAlert()
        alert.messageText = "Remove Studio projects?"
        alert.informativeText = """
        This removes \(history.studioEntries.count) Studio projects, so they can’t be edited again. \
        Videos you exported aren’t touched.
        """
        alert.addButton(withTitle: "Remove Projects")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            history.clearStudio(keeping: openProjects)
            objectWillChange.send()
        }
    }

    private func makeGIF(from video: URL, on screen: NSScreen?) {
        let destination = availableFile(captureFilename("Recording", extension: "gif"), in: outputFolder)
        showToast(symbol: "photo.stack", title: "Creating GIF…")
        let previous = gifConversion
        let conversion = Task {
            await previous?.value
            do {
                try await GIFEncoder.convert(video, to: destination)
                try? FileManager.default.removeItem(at: video)
            } catch {
                // The temporary video is the only copy of the recording, so it is kept for another try.
                let name = destination.deletingPathExtension().lastPathComponent
                let kept = await RecordingRecovery.keep([video], named: name)
                showSaveError("Couldn’t create the GIF", kept.map { RecordingSaveError(underlying: error, recovered: $0) } ?? error)
                return
            }
            if !quitAfterRecording {
                do { try show(.screenshot(loadGIF(destination)), on: screen) } catch {
                    showError("Couldn’t open the GIF", error.localizedDescription)
                }
            }
        }
        gifConversion = conversion
        Task {
            await conversion.value
            if gifConversion == conversion { gifConversion = nil }
        }
    }

    /// Shows a countdown in the middle of the screen. Returns false when Esc cancels it.
    func countdown(_ seconds: Int, on screen: NSScreen?) async -> Bool {
        guard seconds > 0 else { return true }
        let model = CountdownModel(total: seconds)
        let size = CGSize(width: 240, height: 260)
        let panel = CapturePanel.overlay(CGRect(origin: .zero, size: size), title: "Countdown", level: .screenSaver)
        let content = FirstMouseHostingView(rootView: CountdownView(model: model))
        content.sizingOptions = []
        panel.contentView = content
        if let frame = (screen ?? NSScreen.atPointer)?.frame {
            panel.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        final class Flag { var cancelled = false }
        let flag = Flag()
        panel.onKey = { event in
            guard Int(event.keyCode) == kVK_Escape else { return false }
            flag.cancelled = true
            return true
        }
        panel.fadeIn(makeKey: true)
        // Gone at once, so it can't show up in the capture that follows.
        defer { panel.orderOut(nil) }
        let start = ContinuousClock.now
        let total = Duration.seconds(seconds)
        while !flag.cancelled {
            let elapsed = start.duration(to: .now)
            if elapsed >= total { break }
            let left = total - elapsed
            model.remaining = Int(left.components.seconds) + (left.components.attoseconds > 0 ? 1 : 0)
            withAnimation(.linear(duration: 0.05)) {
                model.progress = elapsed / total
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !flag.cancelled
    }

    @objc func checkForUpdates() { updates.checkForUpdates() }
    @objc func pauseRecording() { recording?.pause() }
    @objc func resumeRecording() { recording?.resume() }
    @objc func restartRecording() {
        guard let recording, recording.phase == .recording || recording.phase == .paused else { return }
        recording.restart()
        studio?.restart()
    }

    @objc func deleteRecording() { recording?.discard() }

    /// The recorded part of the screen in screen coordinates, used to place the camera bubble.
    private func recordingArea(_ source: CaptureSource, screen: NSScreen?) -> CGRect {
        guard let screen = screen ?? NSScreen.atPointer else { return .zero }
        if case let .display(_, region?) = source {
            return CGRect(x: screen.frame.minX + region.minX, y: screen.frame.maxY - region.maxY,
                          width: region.width, height: region.height)
        }
        return screen.visibleFrame
    }

    private func showCamera(in area: CGRect, inCapture: Bool = true) {
        closeCamera()
        guard let bubble = CameraBubble() else {
            showError("Couldn’t open the camera", "No camera is available, so this recording continues without it.")
            return
        }
        cameraBubble = bubble
        bubble.show(in: area)
        if inCapture { ScreenCapture.includedWindowIDs.insert(bubble.windowID) }
    }

    private func closeCamera() {
        guard let cameraBubble else { return }
        ScreenCapture.includedWindowIDs.remove(cameraBubble.windowID)
        cameraBubble.close()
        self.cameraBubble = nil
    }

    private func showKeystrokes(in area: CGRect) {
        closeKeystrokes()
        if !KeystrokeOverlay.isAllowed {
            // The prompt links to System Settings. Keys show from the next recording once it's allowed.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            showToast(symbol: "keyboard", title: "Keystrokes need Accessibility", detail: "Allow \(appName), then they show from the next recording.")
            return
        }
        let overlay = KeystrokeOverlay(mode: keystrokes, area: area)
        overlay.show()
        keystrokeOverlay = overlay
        ScreenCapture.includedWindowIDs.insert(overlay.windowID)
    }

    private func closeKeystrokes() {
        guard let keystrokeOverlay else { return }
        ScreenCapture.includedWindowIDs.remove(keystrokeOverlay.windowID)
        keystrokeOverlay.close()
        self.keystrokeOverlay = nil
    }

    /// Asks for camera or microphone access the first time. If access was denied earlier, offers
    /// System Settings and records without that device.
    private func deviceAllowed(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default:
            let camera = media == .video
            let device = camera ? "camera" : "microphone"
            offerPrivacySettings(
                "\(device.capitalized) access is off",
                """
                This recording continues without the \(device). \
                To \(camera ? "show yourself" : "record your voice"), allow \(appName) under Privacy & Security → \(device.capitalized).
                """,
                pane: camera ? "Privacy_Camera" : "Privacy_Microphone", dismiss: "Continue"
            )
            return false
        }
    }

    /// Explains that a privacy permission is off and offers to open its pane in System Settings.
    private func offerPrivacySettings(_ title: String, _ message: String, pane: String, dismiss: String, reopen: Bool = false) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: dismiss)
        if reopen { alert.addButton(withTitle: "Quit & Reopen") }
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: PermissionStatus.openPrivacy(pane)
        case .alertThirdButtonReturn: CrashRelaunch.relaunch()
        default: break
        }
    }

    func stopRecording() {
        recording?.stop()
    }

    func showPicker() {
        if picker?.isVisible == true {
            closePicker(animated: true)
            return
        }
        guard let screen = NSScreen.atPointer else { return }
        // Wide enough for every mode.
        let width: CGFloat = 1040
        let height: CGFloat = 130
        // The SwiftUI views draw their own shadows, which follow layout changes, so no panel draws one.
        let panel = CapturePanel.overlay(CGRect(x: 0, y: 0, width: width, height: height), title: "Capture Picker")
        let content = FirstMouseHostingView(rootView: PickerView(app: self))
        content.sizingOptions = []
        panel.contentView = content
        let visible = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: visible.midX - width / 2, y: visible.minY + visible.height * 0.18))
        panel.onKey = { [weak self] event in self?.pickerKey(event) ?? false }
        panel.delegate = self
        picker = panel
        panel.fadeIn(makeKey: true)
    }

    /// Single-letter shortcuts for each All-In-One mode, shown in the button tooltips.
    private func pickerKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard !event.isARepeat, modifiers.isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: closePicker(animated: true)
        case kVK_ANSI_A: begin(.area)
        case kVK_ANSI_F: begin(.fullscreen)
        case kVK_ANSI_W: begin(.window)
        case kVK_ANSI_R: begin(.area, purpose: .recording)
        case kVK_ANSI_P: capturePreviousArea()
        case kVK_ANSI_S: begin(.area, purpose: .scrolling)
        case kVK_ANSI_O: begin(.area, purpose: .ocr)
        case kVK_ANSI_T: selfTimer = CaptureOptions.delays.first { $0 > selfTimer } ?? 0
        default: return false
        }
        return true
    }

    /// Closes the picker. Captures close it at once so it never shows up in the shot.
    func closePicker(animated: Bool = false) {
        let panel = picker
        picker = nil
        if animated { panel?.fadeOut() } else { panel?.orderOut(nil) }
    }

    /// Adds a capture to Quick Preview. New captures also go to history and run the after-capture actions.
    private func show(_ item: PreviewItem, on screen: NSScreen?, record: Bool = true) {
        // Studio projects follow their own limit, so they're kept even with capture history off.
        if record, historyRetention >= 0 || item.isStudio { history.add(item) }
        let actions: Set<AfterCaptureAction> = switch item {
        case let .screenshot(result) where record: afterCapture.actions(screenshot: true, gif: result.type == .gif)
        case .recording where record: afterCapture.actions(screenshot: false)
        default: [.overlay]
        }
        let item = runAfterCapture(actions, for: item, on: screen)
        let opensEditor = actions.contains(.annotate) || actions.contains(.editVideo)
        guard actions.contains(.overlay) || opensEditor else {
            refreshMenu()
            return
        }
        // A stack already on this screen makes room first, so the new card slides into it (see `growPreview`).
        // A hidden one slides in from the edge with the card already in place, instead of two motions at once.
        let target = screen ?? NSScreen.main
        let inPlace = actions.contains(.overlay) && preview?.isVisible == true && preview?.screen == target
        if inPlace {
            if let target { previewCapacity = PreviewLayout.capacity(height: target.visibleFrame.height - 20) }
            let count = items.count + (items.contains { $0.id == item.id } ? 0 : 1)
            growPreview(to: previewSize(items: count, collapsed: false))
        }
        var transaction = Transaction()
        transaction.disablesAnimations = !inPlace
        withTransaction(transaction) {
            // Restoring a capture that is already here moves it to the bottom of the stack.
            items.removeAll { $0.id == item.id }
            items.append(item)
            itemIndex = items.count - 1
        }
        if actions.contains(.overlay) { showPreview(on: screen) }
        refreshMenu()
        switch item {
        case let .screenshot(result) where actions.contains(.annotate): annotate(result)
        case let .recording(video) where actions.contains(.editVideo): editVideo(video)
        default: break
        }
    }

    /// Returns the item with its saved file, so Quick Preview shows Show in Finder and Move to Trash for it.
    private func runAfterCapture(_ actions: Set<AfterCaptureAction>, for item: PreviewItem, on screen: NSScreen?) -> PreviewItem {
        do {
            switch item {
            case var .screenshot(result):
                if actions.contains(.copy) { try result.copyToPasteboard() }
                if actions.contains(.save), result.fileURL == nil { result.fileURL = try result.save(in: outputFolder) }
                if actions.contains(.pin), result.type != .gif { pin(result, on: screen) }
                return .screenshot(result)
            case let .recording(video):
                if actions.contains(.copy) {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.writeObjects([video.url as NSURL])
                }
            }
        } catch {
            showError("Couldn’t finish the capture", error.localizedDescription)
        }
        return item
    }

    private func reopenPreview() {
        guard currentItem != nil else { return }
        showPreview(on: NSScreen.atPointer)
        preview?.makeKey()
    }

    /// Captures shown as cards, oldest at the top. Older ones past what fits on screen wait out of sight.
    var shownPreviews: Range<Int> { max(0, items.count - previewCapacity)..<items.count }

    /// Cards have a fixed size, so the panel only grows with the number of captures.
    private var previewSize: CGSize { previewSize(items: items.count, collapsed: previewCollapsed) }

    private func previewSize(items count: Int, collapsed: Bool) -> CGSize {
        PreviewLayout.size(cards: min(count, previewCapacity), hidden: count > previewCapacity, collapsed: collapsed)
    }

    /// The panel's frame in the bottom corner of `screen`, standing on the bottom edge. The folded tab is
    /// centered under the card column.
    private func previewFrame(on screen: NSScreen?, size: CGSize? = nil) -> CGRect? {
        guard let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return nil }
        let size = size ?? previewSize, inset = PreviewLayout.inset
        let column = PreviewLayout.card.width + 2 * PreviewLayout.margin
        let columnX = previewOnRight ? visible.maxX - inset - column : visible.minX + inset
        return CGRect(origin: CGPoint(x: columnX + (column - size.width) / 2, y: visible.minY), size: size)
    }

    /// Shows the stack, unfolded unless `expand` is false. A hidden stack slides in from the screen edge,
    /// or fades in where it was if `slide` is false.
    private func showPreview(on screen: NSScreen?, expand: Bool = true, slide: Bool = true) {
        let panel = preview ?? CapturePanel.overlay(CGRect(origin: .zero, size: previewSize), title: "Quick Preview")
        if preview == nil {
            let content = FirstMouseHostingView(rootView: PreviewView(app: self))
            // An image's intrinsic size can resize the panel past the screen edge.
            content.sizingOptions = []
            panel.contentView = content
            panel.onKey = { [weak self] in self?.previewKey($0) ?? false }
            panel.onScroll = { [weak self] in self?.previewScroll($0) ?? false }
            preview = panel
        }
        guard let screen = screen ?? NSScreen.main else { return }
        previewCapacity = PreviewLayout.capacity(height: screen.visibleFrame.height - 20)
        if !shownPreviews.contains(itemIndex) { itemIndex = max(0, items.count - 1) }
        previewPull = 0
        previewSwipe = 0
        scheduleAutoClose()
        if panel.isVisible, panel.screen == screen {
            panel.cancelFade()
            if expand, previewCollapsed {
                expandPreview()
            } else {
                fitPreview()
            }
            return
        }
        if expand { previewCollapsed = false }
        guard let target = previewFrame(on: screen) else { return }
        if panel.isVisible {
            panel.cancelFade()
            panel.animateFrame(to: target)
            return
        }
        panel.setFrame(target, display: false)
        panel.fadeIn(from: slide ? offscreen(target) : nil)
    }

    /// Hides Quick Preview after the chosen delay, waiting while the pointer is over it or a button is held.
    /// A card dragged to another app leaves the stack with the button down, and hiding it then would
    /// slide the stack away mid-drag.
    private func scheduleAutoClose() {
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
        guard previewAutoClose > 0 else { return }
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(previewAutoClose), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let preview = self.preview, preview.isVisible else { return }
                let busy = preview.frame.contains(NSEvent.mouseLocation) || NSEvent.pressedMouseButtons & 1 != 0
                if busy { self.scheduleAutoClose() } else { self.hidePreview() }
            }
        }
    }

    /// Fits the panel to the cards. It grows at once and shrinks once the cards have animated out.
    private func fitPreview() {
        growPreview(to: previewSize)
        previewFitToken += 1
        let token = previewFitToken
        // A later change restarts the wait, so the panel never shrinks under a card that is still moving.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.slide + 0.1) { [weak self] in
            guard let self, token == previewFitToken, let preview, preview.isVisible,
                  let target = previewFrame(on: preview.screen) else { return }
            preview.setFrame(target, display: true)
        }
    }

    /// Makes room for content of `size` before it animates in. Growing the panel moves the stack inside it,
    /// since SwiftUI measures from the top, and that move would animate along with the cards and make the
    /// stack jump. So the panel grows and lays out first, and the animated change comes after.
    private func growPreview(to size: CGSize) {
        guard let preview, preview.isVisible, let target = previewFrame(on: preview.screen, size: size),
              target.width > preview.frame.width || target.height > preview.frame.height else { return }
        let grown = CGSize(width: max(target.width, preview.frame.width), height: max(target.height, preview.frame.height))
        let x = previewOnRight ? target.maxX - grown.width : target.minX
        preview.setFrame(CGRect(origin: CGPoint(x: x, y: target.minY), size: grown), display: true)
        preview.contentView?.layoutSubtreeIfNeeded()
    }

    /// Sliding the stack down folds it into a tab at the screen edge. Sliding up on the tab brings it back.
    /// Swiping a card toward the screen edge closes it. The cards follow a trackpad and act on release,
    /// once past `PreviewLayout.collapseDistance` or `PreviewLayout.dismissDistance`.
    private func previewScroll(_ event: NSEvent) -> Bool {
        // Momentum after the fingers lift would pull again or reopen the tab.
        if !event.momentumPhase.isEmpty { return true }
        // Follow the fingers, not the content, so the gesture works with natural scrolling on or off.
        // A wheel rolled toward you counts as down.
        let scale: CGFloat = (event.hasPreciseScrollingDeltas ? 1 : 16) * (event.isDirectionInvertedFromDevice ? 1 : -1)
        let dx = event.scrollingDeltaX * scale, dy = event.scrollingDeltaY * scale
        if previewCollapsed {
            if dy < -1 { expandPreview() }
            return true
        }
        // One gesture moves along one axis, chosen by its first movement.
        if pullAxis == nil, dx != 0 || dy != 0 { pullAxis = abs(dx) > abs(dy) ? .horizontal : .vertical }
        switch pullAxis {
        case .vertical: previewPull = max(0, previewPull + dy)
        case .horizontal: previewSwipe += dx
        case nil: break
        }
        if event.phase == .ended || event.phase == .cancelled {
            endPull()
        } else if event.phase.isEmpty {
            // A mouse wheel has no phases, so the pull ends once the wheel rests.
            wheelPullEnd?.invalidate()
            wheelPullEnd = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.endPull() }
            }
        }
        return true
    }

    private func endPull() {
        wheelPullEnd?.invalidate()
        wheelPullEnd = nil
        pullAxis = nil
        let towardEdge = previewSwipe * (previewOnRight ? 1 : -1)
        if previewPull >= PreviewLayout.collapseDistance {
            collapsePreview()
        } else if towardEdge >= PreviewLayout.dismissDistance {
            // The card leaves from where the fingers let go, on toward the edge.
            removeCurrentPreview()
            previewSwipe = 0
        } else if previewPull > 0 || previewSwipe != 0 {
            withAnimation(Motion.snap) {
                previewPull = 0
                previewSwipe = 0
            }
        }
    }

    /// Folds the stack into a tab that shows how many captures wait in it.
    func collapsePreview() {
        guard preview?.isVisible == true, !previewCollapsed else { return }
        withAnimation(Motion.snap) {
            previewCollapsed = true
            previewPull = 0
        }
        fitPreview()
    }

    func expandPreview() {
        guard previewCollapsed else { return }
        growPreview(to: previewSize(items: items.count, collapsed: false))
        withAnimation(Motion.snap) { previewCollapsed = false }
        fitPreview()
        scheduleAutoClose()
    }

    private func previewKey(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, let pressed = Shortcut(event: event) else { return false }
        for action in Action.previewActions where bindings[action]?.matches(pressed) == true {
            usePreview(action)
            return true
        }
        if let copy = bindings[.copy], copy.modifiers & UInt32(optionKey) == 0,
           copy.key == pressed.key, pressed.modifiers == copy.modifiers | UInt32(optionKey) {
            usePreview(.copy, keep: true)
            return true
        }
        guard pressed.modifiers == 0 else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: hidePreview()
        case kVK_Space: quickLook()
        case kVK_UpArrow, kVK_LeftArrow: if previewCollapsed { expandPreview() } else { movePreview(by: -1) }
        case kVK_DownArrow where itemIndex == shownPreviews.upperBound - 1: collapsePreview()
        case kVK_DownArrow, kVK_RightArrow: movePreview(by: 1)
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
        if action == .annotate {
            switch currentItem {
            case let .screenshot(result) where result.type == .gif: return
            case let .screenshot(result): annotate(result)
            case let .recording(video): editVideo(video)
            }
            return
        }
        do {
            switch (action, currentItem) {
            case let (.save, .screenshot(result)) where result.fileURL != nil:
                NSWorkspace.shared.activateFileViewerSelecting([result.fileURL!])
                return
            case let (.copy, .screenshot(result)): try result.copyToPasteboard()
            case let (.save, .screenshot(result)): try showSavedToast(result.save(in: outputFolder))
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

    /// Opens Annotate for a Quick Preview screenshot. Copying or saving there consumes the capture,
    /// like the same actions in Quick Preview. Closing keeps it, with the edits applied.
    func annotate(_ result: CaptureResult) {
        guard let annotator = AnnotateWindow(result: result, folder: outputFolder, reduction: compressionReduction) else {
            showError("Couldn’t open the screenshot", CaptureError.emptyImage.localizedDescription)
            return
        }
        annotators.append(annotator)
        hidePreview()
        annotator.onFinish = { [weak self, weak annotator] outcome in
            guard let self else { return }
            annotators.removeAll { $0 === annotator }
            let index = items.firstIndex { if case let .screenshot(item) = $0 { item.id == result.id } else { false } }
            if case let .saved(url) = outcome { showSavedToast(url) }
            switch outcome {
            case .copied, .saved, .dropped:
                if let index {
                    items.remove(at: index)
                    itemIndex = max(0, min(itemIndex, items.count - 1))
                }
                refreshMenu()
                if items.isEmpty { return }
            case let .closed(png):
                if let index, let png, let edited = try? CaptureResult(png: png) {
                    items[index] = .screenshot(edited)
                    itemIndex = index
                }
            }
            if currentItem != nil { showPreview(on: NSScreen.atPointer) }
        }
        annotator.show()
    }

    /// Opens the video editor for a Quick Preview recording. Saving writes an "(edited)" copy next to
    /// the original and swaps it into Quick Preview. The original file is kept.
    func editVideo(_ video: VideoPreview) {
        if let project = video.project {
            openStudio(project)
            return
        }
        guard video.isPlayable else {
            showError("Couldn’t open the recording", "The file can’t be read as a video.")
            return
        }
        let editor = VideoEditorWindow(video: video, reduction: compressionReduction) { [weak self] fileExtension in
            self?.editedURL(for: video.url, extension: fileExtension) ?? video.url
        }
        videoEditors.append(editor)
        hidePreview()
        editor.onFinish = { [weak self, weak editor] outcome in
            guard let self else { return }
            videoEditors.removeAll { $0 === editor }
            Task { @MainActor in
                if case let .saved(url) = outcome {
                    if url.pathExtension == "gif", let gif = try? self.loadGIF(url) {
                        self.replace(url: video.url) { .screenshot(gif) }
                    } else {
                        let edited = await VideoPreview.load(url)
                        self.replace(url: video.url) { .recording(edited) }
                    }
                }
                if self.currentItem != nil { self.showPreview(on: NSScreen.atPointer) }
            }
        }
        editor.show()
    }

    /// Shows the current capture full size in Quick Look, or hides Quick Look if it's open.
    /// Screenshots aren't on disk until saved, so they're written to a temporary file first.
    func quickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let url = currentFile(failure: "Couldn’t preview the screenshot") else { return }
        quickLookURL = url
        NSApp.activate()
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    /// The current capture as a file, written to a temporary folder for unsaved screenshots.
    private func currentFile(failure: String) -> URL? {
        switch currentItem {
        case let .screenshot(result):
            do {
                return try result.temporaryFile()
            } catch {
                showError(failure, error.localizedDescription)
                return nil
            }
        case let .recording(video): return video.url
        case nil: return nil
        }
    }

    /// Apps for the current capture's Open With menu, the default app first.
    var openWithApps: [URL] {
        switch currentItem {
        case let .screenshot(result): OpenWith.apps(for: result.type)
        case .recording: OpenWith.apps(for: .mpeg4Movie)
        case nil: []
        }
    }

    func openCurrent(with app: URL) {
        guard let url = currentFile(failure: "Couldn’t open the capture") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func mailCurrent() {
        guard let url = currentFile(failure: "Couldn’t attach the capture"),
              let service = NSSharingService(named: .composeEmail) else { return }
        service.perform(withItems: [url])
    }

    /// Saves an unsaved screenshot to the capture folder, then shows the file in Finder.
    /// The card stays either way, since this only shows the file. Save is what closes it.
    func showCurrentInFinder() {
        switch currentItem {
        case var .screenshot(result) where result.fileURL == nil:
            do {
                result.fileURL = try result.save(in: outputFolder)
            } catch {
                showError("Couldn’t save the screenshot", error.localizedDescription)
                return
            }
            items[itemIndex] = .screenshot(result)
            NSWorkspace.shared.activateFileViewerSelecting([result.fileURL!])
        case let .screenshot(result): NSWorkspace.shared.activateFileViewerSelecting([result.fileURL!])
        case let .recording(video): NSWorkspace.shared.activateFileViewerSelecting([video.url])
        case nil: break
        }
    }

    /// The capture's own file on disk, which Move to Trash removes. Files in the history folder belong to
    /// history, and a Studio project's raw recording to the project, so those captures have none.
    func trashableFile(for item: PreviewItem) -> URL? {
        let url: URL?, owners: [URL]
        switch item {
        case let .screenshot(result): (url, owners) = (result.fileURL, [history.folder])
        case let .recording(video): (url, owners) = (video.url, [history.folder] + (video.project.map { [$0] } ?? []))
        }
        guard let path = url?.standardizedFileURL.path,
              !owners.contains(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) else { return nil }
        return url
    }

    /// Moves the current capture's file to the Trash and closes its card. Finder's Put Back restores it.
    func trashCurrent() {
        guard let currentItem, let url = trashableFile(for: currentItem) else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            showError("Couldn’t move the capture to the Trash", error.localizedDescription)
            return
        }
        removeCurrentPreview()
    }

    func rotateCurrentLeft() {
        guard case let .screenshot(result) = currentItem, result.type != .gif else { return }
        do {
            items[itemIndex] = try .screenshot(result.rotatedLeft())
        } catch {
            showError("Couldn’t rotate the screenshot", error.localizedDescription)
        }
    }

    /// Pins the current screenshot in a floating window above everything. It stays in Quick Preview too.
    func pinCurrent() {
        guard case let .screenshot(result) = currentItem, result.type != .gif else { return }
        pin(result, on: preview?.screen ?? NSScreen.atPointer)
    }

    func pin(_ result: CaptureResult, on screen: NSScreen?) {
        let pin = PinWindow(result: result, on: screen)
        pin.onCopy = { [weak self] result in
            do {
                try result.copyToPasteboard()
                self?.showToast(symbol: "doc.on.clipboard.fill", title: "Copied")
            } catch {
                self?.showError("Couldn’t copy the screenshot", error.localizedDescription)
            }
        }
        pin.onSave = { [weak self] result in
            guard let self else { return }
            do {
                try showSavedToast(result.save(in: outputFolder))
            } catch {
                showError("Couldn’t save the screenshot", error.localizedDescription)
            }
        }
        pin.onAnnotate = { [weak self] result in
            guard let self else { return }
            // A screenshot pinned from Quick Preview is still there, so it isn't added twice.
            if let index = items.firstIndex(where: { $0.id == PreviewItem.screenshot(result).id }) {
                itemIndex = index
            } else {
                items.append(.screenshot(result))
                itemIndex = items.count - 1
            }
            annotate(result)
        }
        pin.onClose = { [weak self] pin in
            ScreenCapture.includedWindowIDs.remove(pin.windowID)
            self?.pins.removeAll { $0 === pin }
        }
        pins.append(pin)
        pin.show()
        // Pinned images are part of the screen, so later captures include them.
        ScreenCapture.includedWindowIDs.insert(pin.windowID)
    }

    // MARK: History

    func toggleHistory() {
        closePicker()
        if let historyOverlay, historyOverlay.isVisible {
            historyOverlay.close()
            self.historyOverlay = nil
            return
        }
        let overlay = HistoryOverlay(history: history, on: NSScreen.atPointer)
        overlay.model.onClose = { [weak self] in
            self?.historyOverlay?.close()
            self?.historyOverlay = nil
        }
        overlay.model.onRestore = { [weak self] entry in
            self?.historyOverlay?.close()
            self?.historyOverlay = nil
            self?.restore(entry)
        }
        historyOverlay = overlay
        overlay.show()
    }

    func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear capture history?"
        alert.informativeText = "This removes the copies of \(history.entries.count) captures. Files you saved aren’t touched."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            history.clear()
            objectWillChange.send()
        }
    }

    /// Puts a history entry back into Quick Preview.
    func restore(_ entry: HistoryEntry) {
        let url = history.url(for: entry)
        let screen = NSScreen.atPointer
        switch entry.kind {
        case .screenshot:
            do {
                let type = UTType(filenameExtension: url.pathExtension) ?? .png
                try show(.screenshot(CaptureResult(data: Data(contentsOf: url), type: type, filename: entry.name)),
                         on: screen, record: false)
            } catch {
                showError("Couldn’t restore the capture", error.localizedDescription)
            }
        case .gif:
            do {
                try show(.screenshot(loadGIF(url)), on: screen, record: false)
            } catch {
                showError("Couldn’t restore the capture", error.localizedDescription)
            }
        case .studio:
            if let project = entry.project { openStudio(URL(fileURLWithPath: project)) }
        case .video:
            guard FileManager.default.fileExists(atPath: url.path) else {
                showError("Couldn’t restore the recording", "\(url.path) isn’t there anymore. If it’s on another drive, connect the drive and try again.")
                return
            }
            Task { @MainActor in
                await self.show(.recording(VideoPreview.load(url)), on: screen, record: false)
            }
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    private func editedURL(for url: URL, extension fileExtension: String) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent("\(base) (edited).\(fileExtension)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (edited \(number)).\(fileExtension)")
            number += 1
        }
        return candidate
    }

    /// Swaps the recording at `url` for its edited version.
    private func replace(url: URL, with item: () -> PreviewItem) {
        guard let index = items.firstIndex(where: { $0.id == url.path }) else { return }
        items[index] = item()
    }

    /// The preview frame pushed past its screen edge, where it slides in from and out to.
    private func offscreen(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: previewOnRight ? frame.width : -frame.width, dy: 0)
    }

    func hidePreview() {
        autoCloseTimer?.invalidate()
        previewPull = 0
        previewSwipe = 0
        guard let preview, preview.isVisible else { return }
        preview.fadeOut(to: offscreen(preview.frame))
    }

    func removeCurrentPreview() {
        if let currentItem { removePreview(id: currentItem.id) }
    }

    /// Closes the card for one capture. Drops go by id, since the pointer may have crossed other cards on its way out.
    func removePreview(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        // The cards above move down a place, so the one now under the pointer is the next older capture.
        if index <= itemIndex { itemIndex -= 1 }
        itemIndex = max(0, min(itemIndex, items.count - 1))
        if items.isEmpty { hidePreview() } else { fitPreview() }
        refreshMenu()
    }

    func movePreview(by step: Int) {
        let next = itemIndex + step
        guard shownPreviews.contains(next) else { return }
        itemIndex = next
    }

    /// Makes the card under the pointer the one that shortcuts, buttons and the menu act on.
    func selectPreview(_ index: Int) {
        guard shownPreviews.contains(index) else { return }
        itemIndex = index
    }

    /// Permissions, the macOS shortcut conflict and Start at login. Opens by itself on first launch.
    func showSetupGuide() {
        if setupWindow == nil {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 640),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Set Up \(appName)"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: SetupGuideView(app: self) { [weak window] in window?.close() })
            content.sizingOptions = []
            window.contentView = content
            window.center()
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                UserDefaults.standard.set(false, forKey: "setupGuideOpen")
            }
            setupWindow = window
        }
        defaults.set(true, forKey: "setupGuideOpen")
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    /// Brings the open setup guide back to the front after a permission is answered.
    func raiseSetupGuide() {
        guard setupWindow?.isVisible == true else { return }
        showSetupGuide()
    }

    func showSettings(page: SettingsPage) {
        settingsPage = page
        showSettings()
    }

    @objc func showSettings() {
        closePicker()
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.title = "\(appName) Settings"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            // An empty toolbar gives the taller titlebar, which seats the window buttons inside the sidebar card.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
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
        if notification.object as? NSWindow === picker { closePicker(animated: true) }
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
        systemConflicts = SystemScreenshotShortcuts.conflicts(with: bindings)
        unavailable = shortcuts.register(bindings, skipping: systemConflicts)
        refreshMenu()
    }

    func turnOffSystemShortcuts() {
        SystemScreenshotShortcuts.disable()
        refreshShortcuts()
    }

    /// Asks at launch, since sharing keys with macOS opens both screenshot tools on one press.
    private func offerToTurnOffSystemShortcuts() {
        let suppressKey = "keepSystemScreenshotShortcuts"
        guard !defaults.bool(forKey: suppressKey) else { return }
        let keys = systemConflicts.compactMap { bindings[$0]?.glyphs }.sorted().joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = "macOS screenshot shortcuts use \(keys)"
        alert.informativeText = """
        Turn them off so these keys open \(appName) instead of the macOS screenshot tool. \
        You can turn them back on in System Settings → Keyboard → Keyboard Shortcuts → Screenshots.
        """
        alert.addButton(withTitle: "Turn Off macOS Shortcuts")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again"
        NSApp.activate()
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { defaults.set(true, forKey: suppressKey) }
        if response == .alertFirstButtonReturn { turnOffSystemShortcuts() }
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
            if Int(event.keyCode) == kVK_Escape, event.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]) {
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
        if !SystemScreenshotShortcuts.conflicts(with: [action: shortcut]).isEmpty {
            shortcutMessage = "\(shortcut.glyphs) is a macOS screenshot shortcut. Turn it off in System Settings first."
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

    /// Like `showError`, and when the footage was kept elsewhere, says where and offers to show it.
    private func showSaveError(_ title: String, _ error: Error) {
        guard let saved = error as? RecordingSaveError else { return showError(title, error.localizedDescription) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        let place = (saved.recovered.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        alert.informativeText = "\(saved.underlying.localizedDescription)\n\nWhat you recorded was kept in \(place)."
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([saved.recovered])
        }
    }
}

extension AppController: @preconcurrency QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURL == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        quickLookURL as NSURL?
    }
}

// swiftlint:enable file_length type_body_length
