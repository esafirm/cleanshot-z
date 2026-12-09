import Foundation

/// What happens right after a capture, chosen separately for screenshots and recordings.
enum AfterCaptureAction: String, CaseIterable, Codable, Identifiable {
    case overlay, copy, save, annotate, pin, editVideo

    var id: Self { self }

    var title: String {
        switch self {
        case .overlay: "Show Quick Access Overlay"
        case .copy: "Copy file to clipboard"
        case .save: "Save"
        case .annotate: "Open Annotate tool"
        case .pin: "Pin to the screen"
        case .editVideo: "Open Video Editor"
        }
    }

    var forScreenshots: Bool { self != .editVideo }
    var forRecordings: Bool { self != .annotate && self != .pin }
}

struct AfterCaptureSettings: Codable, Equatable {
    var screenshot: Set<AfterCaptureAction> = [.overlay]
    var recording: Set<AfterCaptureAction> = [.overlay, .save]

    /// The actions for a capture. GIFs follow the recording column but can't open the video editor.
    func actions(screenshot isScreenshot: Bool, gif: Bool = false) -> Set<AfterCaptureAction> {
        if isScreenshot && !gif { return screenshot.filter(\.forScreenshots) }
        var actions = recording.filter(\.forRecordings)
        if gif { actions.remove(.editVideo) }
        // Recordings are written to the export folder as they're made.
        actions.insert(.save)
        return actions
    }

    func contains(_ action: AfterCaptureAction, recording isRecording: Bool) -> Bool {
        isRecording ? recording.contains(action) : screenshot.contains(action)
    }

    mutating func set(_ action: AfterCaptureAction, recording isRecording: Bool, on: Bool) {
        if isRecording {
            if on { recording.insert(action) } else { recording.remove(action) }
        } else {
            if on { screenshot.insert(action) } else { screenshot.remove(action) }
        }
    }
}
