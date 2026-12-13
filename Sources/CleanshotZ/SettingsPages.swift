import AppKit
import SwiftUI

/// Settings → Studio: what new Studio recordings start with, and how long projects are kept.
struct StudioSettingsPage: View {
    @ObservedObject var app: AppController

    var body: some View {
        Form {
            Section {
                Toggle("Background", isOn: $app.studioDefaults.background.visible)
                Group {
                    LabeledContent("Backdrop") {
                        BackgroundFillGrid(selected: app.studioDefaults.background.fill) { app.studioDefaults.background.fill = $0 }
                    }
                    slider("Padding", value: $app.studioDefaults.background.padding, in: 0.02...0.2)
                    slider("Corner radius", value: $app.studioDefaults.background.cornerRadius, in: 0...0.08)
                    Toggle("Shadow", isOn: $app.studioDefaults.background.shadow)
                    Picker("Aspect ratio", selection: $app.studioDefaults.background.aspect) {
                        ForEach(StudioBackground.Aspect.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                .disabled(!app.studioDefaults.background.visible)
            } header: {
                Text("Background")
            } footer: {
                Text("New Studio recordings start with these settings, and you can change each one in the editor. Projects you already have keep theirs.")
                    .foregroundStyle(.secondary)
            }
            Section("Cursor") {
                Toggle("Show cursor", isOn: $app.studioDefaults.cursor.visible)
                Group {
                    slider("Size", value: $app.studioDefaults.cursor.size, in: 0.5...4, label: String(format: "%.1f×", app.studioDefaults.cursor.size))
                    slider("Smoothing", value: $app.studioDefaults.cursor.smoothing, in: 0...1)
                    Toggle("Hide when idle", isOn: $app.studioDefaults.cursor.hidesWhenIdle)
                    Picker("Click effect", selection: $app.studioDefaults.cursor.clickStyle) {
                        Text("None").tag(StudioCursorStyle.ClickStyle.none)
                        Text("Ring").tag(StudioCursorStyle.ClickStyle.ring)
                        Text("Filled").tag(StudioCursorStyle.ClickStyle.filled)
                    }
                }
                .disabled(!app.studioDefaults.cursor.visible)
            }
            Section {
                Toggle("Add Smart Zooms", isOn: $app.studioDefaults.smartZooms)
                slider("Zoom level", value: $app.studioDefaults.zoomScale, in: StudioZoom.scales,
                       label: String(format: "%.2g×", app.studioDefaults.zoomScale))
                    .disabled(!app.studioDefaults.smartZooms)
                slider("Motion blur", value: $app.studioDefaults.motionBlur, in: 0...1,
                       label: app.studioDefaults.motionBlur < 0.01 ? "Off" : nil)
            } header: {
                Text("Zoom")
            } footer: {
                Text("Smart Zooms follow your clicks and typing. Motion blur softens zoom moves and a fast cursor.")
                    .foregroundStyle(.secondary)
            }
            Section("Shortcuts") {
                Toggle("Show shortcuts", isOn: $app.studioDefaults.keystrokes.visible)
                Group {
                    Picker("Position", selection: $app.studioDefaults.keystrokes.position) {
                        ForEach(StudioKeystrokeStyle.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Size", selection: $app.studioDefaults.keystrokes.size) {
                        ForEach(StudioKeystrokeStyle.Size.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Style", selection: $app.studioDefaults.keystrokes.dark) {
                        Text("Dark").tag(true)
                        Text("Light").tag(false)
                    }
                }
                .disabled(!app.studioDefaults.keystrokes.visible)
            }
            Section {
                Picker("Corner", selection: $app.studioDefaults.cameraCorner) {
                    ForEach(StudioCameraStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Mirror", isOn: $app.studioDefaults.cameraMirrored)
            } header: {
                Text("Camera")
            } footer: {
                Text("The camera keeps the shape and size its bubble had while recording.")
                    .foregroundStyle(.secondary)
            }
            Section("Export") {
                Picker("Format", selection: $app.studioDefaults.export.format) {
                    ForEach(StudioExportSettings.Format.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Group {
                    Picker("Codec", selection: $app.studioDefaults.export.codec) {
                        ForEach(StudioExportSettings.Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Resolution", selection: $app.studioDefaults.export.resolution) {
                        ForEach(StudioExportSettings.Resolution.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Frame rate", selection: $app.studioDefaults.export.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    Picker("Quality", selection: $app.studioDefaults.export.quality) {
                        ForEach(StudioExportSettings.Quality.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                .disabled(app.studioDefaults.export.format == .gif)
            }
            StudioProjectsSection(app: app, history: app.history)
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { app.studioDefaults = StudioDefaults() }
                        .disabled(app.studioDefaults == StudioDefaults())
                }
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, label: String? = nil) -> some View {
        LabeledContent(title) {
            Text(verbatim: label ?? "\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Slider(value: value, in: range)
                .frame(width: 160)
                .labelsHidden()
        }
    }
}

/// Settings → Advanced: options most people set once, if ever, with About at the bottom.
struct AdvancedSettingsPage: View {
    @ObservedObject var app: AppController

    var body: some View {
        Form {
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
                Text(
                    """
                    Starting point for the Compress option in Annotate and the video editor. \
                    Compression is applied when you export, and the original capture is kept.
                    """
                )
                .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Recording", value: "MP4 (H.264), 30 fps")
                LabeledContent("Saving from the video editor", value: "H.264 or HEVC")
                LabeledContent("Encoder", value: "Hardware when available")
            } header: {
                Text("Video")
            } footer: {
                Text(
                    """
                    Exports use the Mac’s media engine, which is faster and keeps the fans quiet. \
                    Without one for the chosen size or codec, they encode in software.
                    """
                )
                .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Studio projects") {
                    Button("Show in Finder") {
                        let folder = StudioLibrary.defaultFolder
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Each project folder holds the raw recording, the camera, the cursor and key log, and your edits.")
                    .foregroundStyle(.secondary)
            }
            AboutSection(app: app, updates: app.updates)
        }
    }
}
