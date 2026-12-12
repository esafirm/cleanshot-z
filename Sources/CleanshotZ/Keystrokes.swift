import AppKit
import ApplicationServices
import Carbon
import SwiftUI

/// Which keys a recording shows.
enum KeystrokeMode: String, CaseIterable, Identifiable {
    case off, shortcuts, all
    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .shortcuts: "Shortcuts only"
        case .all: "All keys"
        }
    }
}

/// How one key press is shown. Typed characters run together, shortcuts each get their own label.
struct Keystroke: Equatable {
    let label: String
    let isTyping: Bool

    private static let named: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "␣", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// `characters` has Shift applied, `baseCharacters` has no modifiers applied. Nil when `mode` hides the key.
    init?(keyCode: Int, characters: String?, baseCharacters: String?, modifiers: NSEvent.ModifierFlags, mode: KeystrokeMode) {
        guard mode != .off else { return nil }
        let held = modifiers.intersection([.control, .option, .shift, .command])
        let isShortcut = !held.intersection([.control, .option, .command]).isEmpty
        let name = Self.named[keyCode]
        if isShortcut {
            guard let key = name ?? baseCharacters?.uppercased(), !key.isEmpty else { return nil }
            self.init(label: Self.symbols(held) + key, isTyping: false)
            return
        }
        guard mode == .all else { return nil }
        if keyCode == kVK_Space {
            self.init(label: " ", isTyping: true)
        } else if let name {
            self.init(label: Self.symbols(held) + name, isTyping: false)
        } else if let characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            self.init(label: characters, isTyping: true)
        } else {
            return nil
        }
    }

    init(label: String, isTyping: Bool) {
        self.label = label
        self.isTyping = isTyping
    }

    /// In the order macOS menus use.
    static func symbols(_ modifiers: NSEvent.ModifierFlags) -> String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text
    }
}

/// What the keystroke overlay shows right now.
@MainActor
final class KeystrokeModel: ObservableObject {
    @Published private(set) var text = ""
    private var typing = false
    private var hide: Task<Void, Never>?

    func add(_ stroke: Keystroke) {
        if stroke.isTyping, typing, !text.isEmpty {
            text = String((text + stroke.label).suffix(48))
        } else {
            text = stroke.isTyping && stroke.label == " " ? "␣" : stroke.label
        }
        typing = stroke.isTyping
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.text = ""
            self?.typing = false
        }
    }
}

private struct KeystrokeView: View {
    @ObservedObject var model: KeystrokeModel

    var body: some View {
        ZStack {
            if !model.text.isEmpty {
                Text(model.text)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black.opacity(0.72)))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeOut(duration: 0.15), value: model.text.isEmpty)
    }
}

/// Shows the keys pressed during a recording near the bottom of the recorded area. Like the camera bubble,
/// it's included in display recordings, so its window stays on screen and only its content comes and goes.
@MainActor
final class KeystrokeOverlay {
    private let panel: CapturePanel
    private let model = KeystrokeModel()
    private var monitors: [Any] = []

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    /// Global key events need Accessibility access.
    static var isAllowed: Bool { AXIsProcessTrusted() }

    init(mode: KeystrokeMode, area: CGRect) {
        let size = CGSize(width: min(area.width, 760), height: 80)
        let frame = CGRect(x: area.midX - size.width / 2, y: area.minY + 48, width: size.width, height: size.height)
        panel = CapturePanel.overlay(frame, title: "Keystrokes", level: .screenSaver, behavior: NSPanel.everySpace)
        panel.ignoresMouseEvents = true
        let content = NSHostingView(rootView: KeystrokeView(model: model))
        content.sizingOptions = []
        panel.contentView = content
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let stroke = Keystroke(keyCode: Int(event.keyCode), characters: event.characters,
                                         baseCharacters: event.characters(byApplyingModifiers: []),
                                         modifiers: event.modifierFlags, mode: mode) else { return }
            MainActor.assumeIsolated { self?.model.add(stroke) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handle) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { handle($0); return $0 }) {
            monitors.append(local)
        }
    }

    func show() { panel.orderFrontRegardless() }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.orderOut(nil)
    }
}
