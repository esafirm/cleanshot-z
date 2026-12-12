import ApplicationServices
import AVFoundation
import SwiftUI

/// Which privacy permissions the app has, for the setup guide.
@MainActor
final class PermissionStatus: ObservableObject {
    @Published private(set) var screen = CGPreflightScreenCaptureAccess()
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    private var requestedScreen = false

    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        camera = AVCaptureDevice.authorizationStatus(for: .video)
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func requestScreen() {
        // macOS only shows its prompt once. After that the switch is in System Settings.
        if requestedScreen || !CGRequestScreenCaptureAccess() {
            Self.openPrivacy("Privacy_ScreenCapture")
        }
        requestedScreen = true
        refresh()
    }

    func requestAccessibility() {
        // Shows the macOS prompt, which links to System Settings. Opening the pane covers a dismissed prompt.
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
            Self.openPrivacy("Privacy_Accessibility")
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
                        detail: "Needed for every screenshot and recording. macOS may ask you to quit and reopen the app after you allow it.",
                        granted: status.screen, action: status.requestScreen)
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
    }

    private func row(_ title: String, symbol: String, required: Bool = false, detail: String,
                     granted: Bool, action: @escaping () -> Void) -> some View {
        LabeledContent {
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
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
