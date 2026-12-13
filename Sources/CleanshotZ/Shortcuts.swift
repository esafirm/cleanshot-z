import AppKit
import Carbon

enum Action: String, CaseIterable, Codable, Identifiable {
    case area, fullscreen, window, picker, record, recordStudio, showPreview, copy, save, annotate, dismiss, previousArea, ocr, scrolling, history

    static let captureActions: [Self] = [.area, .fullscreen, .window, .picker, .record, .recordStudio, .previousArea, .ocr, .scrolling]
    static let captureSources: [Self] = [.area, .window, .fullscreen]
    static let globalActions = captureActions + [.showPreview, .history]
    static let previewActions: [Self] = [.copy, .save, .annotate, .dismiss]
    var id: Self { self }

    var title: String {
        switch self {
        case .area: "Capture Area"
        case .fullscreen: "Capture Full Screen"
        case .window: "Capture Window"
        case .picker: "Capture Picker"
        case .record: "Record Screen"
        case .recordStudio: "Record in Studio Mode"
        case .showPreview: "Show Quick Preview"
        case .copy: "Copy"
        case .save: "Save"
        case .annotate: "Annotate"
        case .dismiss: "Hide Quick Preview"
        case .previousArea: "Capture Previous Area"
        case .ocr: "Capture Text"
        case .scrolling: "Scrolling Capture"
        case .history: "Capture History"
        }
    }

    /// Name in `cleanshotz://<name>` links, following CleanShot X's URL scheme. Quick Preview actions have none.
    var urlName: String? {
        switch self {
        case .area: "capture-area"
        case .fullscreen: "capture-fullscreen"
        case .window: "capture-window"
        case .picker: "all-in-one"
        case .record: "record-screen"
        case .recordStudio: "record-studio"
        case .previousArea: "capture-previous-area"
        case .ocr: "capture-text"
        case .scrolling: "scrolling-capture"
        case .showPreview: "show-quick-preview"
        case .history: "open-history"
        case .copy, .save, .annotate, .dismiss: nil
        }
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "cleanshotz", let name = url.host()?.lowercased(),
              let action = Self.allCases.first(where: { $0.urlName == name }) else { return nil }
        self = action
    }

    var symbol: String {
        switch self {
        case .area: "viewfinder"
        case .fullscreen: "display"
        case .window: "macwindow"
        case .picker: "rectangle.grid.1x2"
        case .record: "video"
        case .recordStudio: "sparkles.tv"
        case .showPreview: "rectangle.on.rectangle"
        case .copy: "document.on.document"
        case .save: "arrow.down.to.line"
        case .annotate: "pencil.tip.crop.circle"
        case .dismiss: "xmark"
        case .previousArea: "arrow.counterclockwise.square"
        case .ocr: "textformat"
        case .scrolling: "arrow.down"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct Shortcut: Codable, Equatable {
    let key: UInt32
    let modifiers: UInt32
    let label: String

    static let defaults: [Action: Self] = [
        .area: .init(key: 21, modifiers: UInt32(cmdKey | shiftKey), label: "4"),
        .fullscreen: .init(key: 20, modifiers: UInt32(cmdKey | shiftKey), label: "3"),
        .picker: .init(key: 23, modifiers: UInt32(cmdKey | shiftKey), label: "5"),
        .record: .init(key: 19, modifiers: UInt32(cmdKey | shiftKey), label: "2"),
        .copy: .init(key: 8, modifiers: UInt32(cmdKey), label: "C"),
        .save: .init(key: 1, modifiers: UInt32(cmdKey), label: "S"),
        .annotate: .init(key: 14, modifiers: UInt32(cmdKey), label: "E"),
        .dismiss: .init(key: 13, modifiers: UInt32(cmdKey), label: "W"),
    ]

    var glyphs: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }
            .map(\.1).joined() + label
    }

    var eventModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    var menuEquivalent: String {
        let special: Int
        switch label {
        case "Space": return " "
        case "↩": return "\r"
        case "⇥": return "\t"
        case "⌫": return "\u{8}"
        case "⎋": return "\u{1b}"
        case "⌤": return "\u{3}"
        case "⌦": special = NSDeleteFunctionKey
        case "←": special = NSLeftArrowFunctionKey
        case "→": special = NSRightArrowFunctionKey
        case "↓": special = NSDownArrowFunctionKey
        case "↑": special = NSUpArrowFunctionKey
        case "Home": special = NSHomeFunctionKey
        case "End": special = NSEndFunctionKey
        case "Page Up": special = NSPageUpFunctionKey
        case "Page Down": special = NSPageDownFunctionKey
        default:
            guard label.hasPrefix("F"), let number = Int(label.dropFirst()), (1...20).contains(number) else {
                return label.count == 1 ? label.lowercased() : ""
            }
            special = NSF1FunctionKey + number - 1
        }
        return UnicodeScalar(special).map(String.init) ?? ""
    }

    func matches(_ other: Self) -> Bool {
        key == other.key && modifiers == other.modifiers
    }

    init(key: UInt32, modifiers: UInt32, label: String) {
        self.key = key
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        let specialKeys: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 76: "⌤",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10",
            111: "F12", 113: "F15", 115: "Home", 116: "Page Up", 117: "⌦",
            118: "F4", 119: "End", 120: "F2", 121: "Page Down", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        let label = specialKeys[event.keyCode]
            ?? event.characters(byApplyingModifiers: [])?.uppercased()
            ?? ""
        guard !label.isEmpty, !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.init(key: UInt32(event.keyCode), modifiers: modifiers, label: label)
    }

    var canRegister: Bool {
        let modifiersWithCommand = UInt32(cmdKey | optionKey | controlKey)
        return modifiers & modifiersWithCommand != 0 || (label.hasPrefix("F") && Int(label.dropFirst()) != nil)
    }
}

@MainActor
final class GlobalShortcuts {
    private static let signature: OSType = 0x4373685A // CshZ
    private var refs: [Action: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var pressed = Set<UInt32>()
    var onPress: ((Action) -> Void)?

    init() {
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id
                )
                // A C callback can't capture Self, so the type is named.
                // swiftlint:disable:next prefer_self_in_static_references
                guard status == noErr, id.signature == GlobalShortcuts.signature,
                      Action.globalActions.indices.contains(Int(id.id)) else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                    manager.pressed.remove(id.id)
                } else if manager.pressed.insert(id.id).inserted {
                    manager.onPress?(Action.globalActions[Int(id.id)])
                }
                return noErr
            },
            events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
    }

    func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        pressed.removeAll()
    }

    /// Registers the global shortcuts and returns the actions that couldn't get theirs. `skipping` stays unregistered.
    func register(_ bindings: [Action: Shortcut], skipping: Set<Action> = []) -> Set<Action> {
        unregisterAll()
        var unavailable = skipping.intersection(bindings.keys)
        for (index, action) in Action.globalActions.enumerated() where !skipping.contains(action) {
            guard let shortcut = bindings[action] else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index))
            if handler != nil,
               RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(),
                                   UInt32(kEventHotKeyExclusive), &ref) == noErr,
               let ref {
                refs[action] = ref
            } else {
                unavailable.insert(action)
            }
        }
        return unavailable
    }
}

/// The macOS screenshot shortcuts from System Settings → Keyboard → Keyboard Shortcuts → Screenshots.
/// macOS runs them before any app hotkey, so an app shortcut on the same keys starts both tools.
enum SystemScreenshotShortcuts {
    private static let domain = "com.apple.symbolichotkeys" as CFString
    private static let hotKeys = "AppleSymbolicHotKeys" as CFString
    private static let shift = 0x20000, control = 0x40000, option = 0x80000, command = 0x100000

    /// Symbolic hotkey IDs with the keys macOS uses when the entry was never changed:
    /// 28 and 29 are ⌘⇧3 to a file or the clipboard, 30 and 31 the same for ⌘⇧4, and 184 is ⌘⇧5.
    private static let defaults: [Int: (ascii: Int, key: Int, flags: Int)] = [
        28: (51, 20, shift | command), 29: (51, 20, shift | control | command),
        30: (52, 21, shift | command), 31: (52, 21, shift | control | command),
        184: (53, 23, shift | command),
    ]

    static func entries() -> [String: Any] {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(hotKeys, domain) as? [String: Any] ?? [:]
    }

    /// The enabled screenshot shortcuts as Carbon key code and modifiers.
    static func enabled(in entries: [String: Any] = entries()) -> [(key: UInt32, modifiers: UInt32)] {
        defaults.compactMap { id, fallback in
            let entry = entries[String(id)] as? [String: Any]
            guard entry?["enabled"] as? Bool ?? true else { return nil }
            let parameters = (entry?["value"] as? [String: Any])?["parameters"] as? [Int]
            let key = parameters?.count == 3 ? parameters![1] : fallback.key
            let flags = parameters?.count == 3 ? parameters![2] : fallback.flags
            var modifiers = 0
            if flags & shift != 0 { modifiers |= shiftKey }
            if flags & control != 0 { modifiers |= controlKey }
            if flags & option != 0 { modifiers |= optionKey }
            if flags & command != 0 { modifiers |= cmdKey }
            return (UInt32(key), UInt32(modifiers))
        }
    }

    /// The actions whose shortcut macOS would also take.
    static func conflicts(with bindings: [Action: Shortcut], in entries: [String: Any] = entries()) -> Set<Action> {
        let system = enabled(in: entries)
        return Set(bindings.compactMap { action, shortcut in
            system.contains { $0.key == shortcut.key && $0.modifiers == shortcut.modifiers } ? action : nil
        })
    }

    /// Turns the macOS screenshot shortcuts off, the same as unticking them in System Settings.
    static func disable() {
        var entries = entries()
        for (id, fallback) in defaults {
            var entry = entries[String(id)] as? [String: Any]
                ?? ["value": ["type": "standard", "parameters": [fallback.ascii, fallback.key, fallback.flags]]]
            entry["enabled"] = false
            entries[String(id)] = entry
        }
        CFPreferencesSetAppValue(hotKeys, entries as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        // Makes the running system pick up the change without logging out.
        let activate = Process()
        activate.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        activate.arguments = ["-u"]
        if (try? activate.run()) != nil { activate.waitUntilExit() }
    }
}
