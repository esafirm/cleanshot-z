import ApplicationServices
import AVFoundation
import Combine
import SwiftUI

/// Which privacy permissions the app has, for the setup guide.
@MainActor
final class PermissionStatus: ObservableObject {
    @Published private(set) var screen = CGPreflightScreenCaptureAccess()
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    /// Goes up when a permission is granted or a camera or microphone prompt is answered,
    /// so the guide can come back in front of System Settings or the prompt.
    @Published private(set) var answered = 0

    /// macOS only tells a running app about Screen Recording after it reopens, so once it was asked for,
    /// a missing permission may just be waiting for that.
    var screenNeedsReopen: Bool { !screen && ScreenAccess.wasRequested }

    func refresh() {
        let newScreen = CGPreflightScreenCaptureAccess(), newAccessibility = AXIsProcessTrusted()
        let newCamera = AVCaptureDevice.authorizationStatus(for: .video)
        let newMicrophone = AVCaptureDevice.authorizationStatus(for: .audio)
        if (newScreen && !screen) || (newAccessibility && !accessibility)
            || (camera == .notDetermined && newCamera != .notDetermined) || (newCamera == .authorized && camera != .authorized)
            || (microphone == .notDetermined && newMicrophone != .notDetermined) || (newMicrophone == .authorized && microphone != .authorized) {
            answered += 1
        }
        screen = newScreen
        accessibility = newAccessibility
        camera = newCamera
        microphone = newMicrophone
    }

    func requestScreen() {
        ScreenAccess.request()
        refresh()
        objectWillChange.send()
    }

    func requestAccessibility() {
        // The first time, the macOS prompt links to System Settings. After that, open the pane directly
        // rather than showing the prompt and the pane together.
        let key = "accessibilityRequested"
        if UserDefaults.standard.bool(forKey: key) {
            Self.openPrivacy("Privacy_Accessibility")
        } else {
            UserDefaults.standard.set(true, forKey: key)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        refresh()
    }

    func request(_ media: AVMediaType) {
        if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: media)
                refresh()
            }
        } else {
            Self.openPrivacy(media == .video ? "Privacy_Camera" : "Privacy_Microphone")
        }
    }

    static func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Asking for Screen Recording. macOS shows its prompt once per install and only lists the app in
/// System Settings after it was asked, so the first request shows the prompt and later ones open the pane.
@MainActor
enum ScreenAccess {
    private static let key = "screenAccessRequested"

    static var wasRequested: Bool { UserDefaults.standard.bool(forKey: key) }

    static func request() {
        if wasRequested {
            PermissionStatus.openPrivacy("Privacy_ScreenCapture")
        } else {
            UserDefaults.standard.set(true, forKey: key)
            _ = CGRequestScreenCaptureAccess()
        }
    }
}

/// Shown on first launch and from Settings → General: the permissions the app uses, the macOS
/// screenshot shortcuts it competes with, and Start at login.
struct SetupGuideView: View {
    @ObservedObject var app: AppController
    @StateObject private var status = PermissionStatus()
    let onDone: () -> Void
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Cleanshot Z").font(.system(size: 20, weight: .semibold))
                    Text("Allow what you need now. You can come back from Settings → General.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            Form {
                Section {
                    row("Screen Recording", symbol: "rectangle.dashed.badge.record", required: true,
                        detail: status.screenNeedsReopen
                            ? "Needed for every screenshot and recording. Once it’s on in System Settings, quit and reopen Cleanshot Z so macOS applies it."
                            : "Needed for every screenshot and recording. macOS may ask you to quit and reopen the app after you allow it.",
                        granted: status.screen, reopen: status.screenNeedsReopen, action: status.requestScreen)
                    row("Accessibility", symbol: "keyboard",
                        detail: "Shows the keys you press in recordings, when Show keystrokes is on.",
                        granted: status.accessibility, action: status.requestAccessibility)
                    row("Camera", symbol: "video",
                        detail: "Shows you in a bubble while recording.",
                        granted: status.camera == .authorized) { status.request(.video) }
                    row("Microphone", symbol: "mic",
                        detail: "Records your voice with a screen recording.",
                        granted: status.microphone == .authorized) { status.request(.audio) }
                } header: {
                    Text("Permissions")
                }
                Section {
                    if app.systemConflicts.isEmpty {
                        Label("⌘⇧3, ⌘⇧4 and ⌘⇧5 open Cleanshot Z.", systemImage: "checkmark.circle.fill")
                            .symbolRenderingMode(.multicolor)
                    } else {
                        LabeledContent {
                            Button("Turn Off", action: app.turnOffSystemShortcuts)
                        } label: {
                            Text("macOS screenshot shortcuts")
                            Text("They use the same keys, so both screenshot tools would open.")
                        }
                    }
                } header: {
                    Text("Shortcuts")
                }
                StartAtLoginSection()
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button(status.screen ? "Done" : "Skip for Now", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
        .frame(width: 560, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(poll) { _ in status.refresh() }
        // A menu bar app loses focus to System Settings or the prompt, and macOS doesn't give it back.
        .onChange(of: status.answered) { app.raiseSetupGuide() }
    }

    private func row(_ title: String, symbol: String, required: Bool = false, detail: String,
                     granted: Bool, reopen: Bool = false, action: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if reopen {
                HStack(spacing: 6) {
                    Button("Open Settings…", action: action)
                    Button("Quit & Reopen", action: CrashRelaunch.relaunch)
                }
            } else {
                Button("Allow…", action: action)
            }
        } label: {
            Label {
                Text(required ? "\(title) (required)" : title)
                Text(detail)
            } icon: {
                Image(systemName: symbol).foregroundStyle(.blue)
            }
        }
    }
}
