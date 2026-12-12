import Foundation

/// The edits a new Studio project starts with, set in Settings → Studio. Projects keep their own copy, so changing
/// these leaves existing projects alone.
struct StudioDefaults: Codable, Equatable {
    var background = StudioBackground()
    var cursor = StudioCursorStyle()
    /// Adds Smart Zooms from clicks and typing when a recording is saved.
    var smartZooms = true
    var zoomScale = StudioZoom.defaultScale
    var motionBlur = 0.5
    var keystrokes = StudioKeystrokeStyle()
    var cameraCorner = StudioCameraStyle.Corner.bottomRight
    var cameraMirrored = true
    var export = StudioExportSettings()

    static let key = "studioDefaults"

    /// The saved defaults. Settings added since they were saved take their standard values.
    static func load(_ store: UserDefaults = .standard) -> StudioDefaults {
        guard let data = store.data(forKey: key) else { return StudioDefaults() }
        return (try? StudioLibrary.decode(data, filling: StudioDefaults())) ?? StudioDefaults()
    }

    func save(_ store: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        store.set(data, forKey: Self.key)
    }

    /// A new project with these edits. The camera's shape and size follow the bubble seen while recording.
    func project(name: String, created: Date, store: UserDefaults = .standard) -> StudioProject {
        var project = StudioProject(name: name, created: created)
        project.background = background
        project.cursor = cursor
        project.autoZoomScale = zoomScale
        // Marking the zooms as added keeps them from being added later.
        project.autoZoomed = !smartZooms
        project.motionBlur = motionBlur
        project.keystrokes = keystrokes
        project.camera = .matchingBubble(store)
        project.camera.corner = cameraCorner
        project.camera.mirrored = cameraMirrored
        project.export = export
        return project
    }
}
