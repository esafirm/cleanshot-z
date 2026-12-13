import AppKit
import SwiftUI

// MARK: - Views

struct StudioEditorView: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                preview
                Divider()
                StudioInspector(model: model)
                    .frame(width: 280)
            }
            Divider()
            StudioTransport(model: model)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .disabled(model.isExporting || model.assets == nil)
        }
        .frame(minWidth: 900, minHeight: 560)
        .background {
            Button("Delete", action: model.deleteSelection)
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(model.isExporting)
                .opacity(0)
                .allowsHitTesting(false)
        }
    }

    private var preview: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let error = model.loadError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            } else {
                PlayerSurface(player: model.player)
                    .padding(.top, 52)
                    .padding([.horizontal, .bottom], 20)
                if model.assets == nil { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { if model.assets != nil, !model.isExporting { model.togglePlayback() } }
    }
}

/// Undo, redo, the canvas shape and Export, at the trailing end of the title bar.
struct StudioToolbar: View {
    @ObservedObject var model: StudioEditorModel
    let export: () -> Void

    static let width: CGFloat = 400

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo || model.isExporting)
                .help("Undo (⌘Z)")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo || model.isExporting)
                .help("Redo (⇧⌘Z)")
            Picker("Aspect ratio", selection: model.binding(\.background.aspect)) {
                ForEach(StudioBackground.Aspect.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(!model.project.background.visible || model.isExporting)
            .help("Shape of the video. Needs the background.")
            if let progress = model.exportProgress {
                ProgressView(value: progress)
                    .frame(width: 100)
                Button("Cancel", action: model.cancelExport)
            } else {
                Button("Export") { model.showsExport.toggle() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.assets == nil)
                    .help("Export an MP4 or a GIF to the capture folder (⌘E)")
                    .popover(isPresented: $model.showsExport, arrowEdge: .bottom) {
                        StudioExportPanel(model: model, export: export)
                    }
            }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.width, height: 38)
    }
}

private struct StudioExportPanel: View {
    @ObservedObject var model: StudioEditorModel
    let export: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Format").foregroundStyle(.secondary)
                    Picker("Format", selection: model.binding(\.export.format, undoable: false)) {
                        ForEach(StudioExportSettings.Format.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if model.project.export.format == .mp4 {
                    GridRow {
                        Text("Codec").foregroundStyle(.secondary)
                        Picker("Codec", selection: model.binding(\.export.codec, undoable: false)) {
                            ForEach(StudioExportSettings.Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Resolution").foregroundStyle(.secondary)
                        Picker("Resolution", selection: model.binding(\.export.resolution, undoable: false)) {
                            ForEach(StudioExportSettings.Resolution.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Frame rate").foregroundStyle(.secondary)
                        Picker("Frame rate", selection: model.binding(\.export.fps, undoable: false)) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Quality").foregroundStyle(.secondary)
                        Picker("Quality", selection: model.binding(\.export.quality, undoable: false)) {
                            ForEach(StudioExportSettings.Quality.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
            }
            if let size = model.exportSize {
                let kind = model.project.export.format == .gif
                    ? "GIF · \(Int(GIFEncoder.defaultFrameRate)) fps" : model.project.export.codec.label
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height)) · \(kind) · \(StudioTransport.clock(model.timeline.duration))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if model.project.export.format == .gif {
                Text("A looping GIF without sound. Short clips make smaller files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Export", action: export)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

private struct StudioInspector: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.tab) {
                ForEach(StudioEditorModel.Tab.allCases, id: \.self) { tab in
                    Image(systemName: tab.symbol).help(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 52)
            .padding(.bottom, 4)
            Text(model.tab.rawValue)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.tab {
                    case .background: background
                    case .cursor: cursor
                    case .zoom: zoom
                    case .camera: camera
                    case .keystrokes: keystrokes
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.isExporting)
    }

    @ViewBuilder
    private var background: some View {
        Toggle("Background", isOn: model.binding(\.background.visible))
            .toggleStyle(.switch)
        Group {
            section("Backdrop") {
                BackgroundFillGrid(selected: model.project.background.fill) { model.edit(\.background.fill, $0) }
            }
            section("Padding") {
                Slider(value: model.binding(\.background.padding), in: 0.02...0.2)
            }
            section("Corner radius") {
                Slider(value: model.binding(\.background.cornerRadius), in: 0...0.08)
            }
            Toggle("Shadow", isOn: model.binding(\.background.shadow))
        }
        .disabled(!model.project.background.visible)
    }

    @ViewBuilder
    private var camera: some View {
        if model.assets != nil, !model.hasCamera {
            Text("This recording has no camera. Turn the camera on in the recording options to record one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Toggle("Show camera", isOn: model.binding(\.camera.visible))
                .toggleStyle(.switch)
            Group {
                section("Shape") {
                    Picker("Shape", selection: model.binding(\.camera.shape)) {
                        ForEach(StudioCameraStyle.Shape.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Size") {
                    Picker("Size", selection: model.binding(\.camera.size)) {
                        ForEach(StudioCameraStyle.Size.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Position") {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            cornerButton(.topLeft)
                            cornerButton(.topRight)
                        }
                        GridRow {
                            cornerButton(.bottomLeft)
                            cornerButton(.bottomRight)
                        }
                    }
                }
                Toggle("Mirror", isOn: model.binding(\.camera.mirrored))
                    .help("Flip the camera like a mirror, the way the bubble showed it while recording")
            }
            .disabled(!model.project.camera.visible)
        }
    }

    private func cornerButton(_ corner: StudioCameraStyle.Corner) -> some View {
        let selected = model.project.camera.corner == corner
        let top = corner == .topLeft || corner == .topRight
        let left = corner == .topLeft || corner == .bottomLeft
        return Button {
            model.edit(\.camera.corner, corner)
        } label: {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(selected ? 0.25 : 0.1))
                .overlay(alignment: Alignment(horizontal: left ? .leading : .trailing, vertical: top ? .top : .bottom)) {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary)
                        .frame(width: 12, height: 12)
                        .padding(6)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
                }
                .frame(width: 72, height: 44)
        }
        .buttonStyle(.plain)
        .help(corner.label)
    }

    @ViewBuilder
    private var keystrokes: some View {
        if model.assets != nil, model.keyCount == 0 {
            Text("No shortcuts were pressed in this recording. Studio logs shortcuts when Cleanshot Z has Accessibility access.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Toggle("Show shortcuts", isOn: model.binding(\.keystrokes.visible))
                .toggleStyle(.switch)
            Group {
                section("Position") {
                    Picker("Position", selection: model.binding(\.keystrokes.position)) {
                        ForEach(StudioKeystrokeStyle.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Size") {
                    Picker("Size", selection: model.binding(\.keystrokes.size)) {
                        ForEach(StudioKeystrokeStyle.Size.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                section("Style") {
                    Picker("Style", selection: model.binding(\.keystrokes.dark)) {
                        Text("Dark").tag(true)
                        Text("Light").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Text(model.keyCount == 1 ? "1 shortcut in this recording." : "\(model.keyCount) shortcuts in this recording.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(!model.project.keystrokes.visible)
        }
    }

    @ViewBuilder
    private var zoom: some View {
        if let selected = model.selectedZoomValue {
            section("Zoom level") {
                HStack {
                    Slider(value: model.zoomBinding(\.scale, fallback: StudioZoom.defaultScale), in: StudioZoom.scales)
                    Text(verbatim: String(format: "%.2g×", selected.scale))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            section("Movement") {
                Picker("Movement", selection: model.zoomBinding(\.follows, fallback: true)) {
                    Text("Follow cursor").tag(true)
                    Text("Stay still").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Text(verbatim: "\(StudioTransport.clock(selected.start)) – \(StudioTransport.clock(selected.end))\(selected.auto ? " · Smart Zoom" : "")")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("Delete Zoom", role: .destructive) { model.deleteZoom(selected.id) }
        } else {
            Text("Select a zoom on the zoom track to change it. Double-click the track to add one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        section("Smart Zooms") {
            Text(model.autoZoomCount == 1 ? "1 zoom added from clicks and typing." : "\(model.autoZoomCount) zooms added from clicks and typing.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Button("Add Zoom") { model.addZoom() }
                    .help("Add a zoom at the playhead")
                Button("Regenerate") { model.regenerateZooms() }
                    .help("Replace the Smart Zooms with new ones. Zooms you added or changed stay.")
            }
        }
        Divider()
        section("Motion blur") {
            HStack {
                Slider(value: model.binding(\.motionBlur), in: 0...1)
                Text(model.project.motionBlur < 0.01 ? "Off" : "\(Int((model.project.motionBlur * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            Text("Blurs zoom moves and a fast cursor.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cursor: some View {
        Toggle("Show cursor", isOn: model.binding(\.cursor.visible))
            .toggleStyle(.switch)
        if model.assets != nil, !model.hasCursorData {
            Text("This recording has no cursor data, so no cursor is drawn.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Group {
            section("Size") {
                HStack {
                    Slider(value: model.binding(\.cursor.size), in: 0.5...4)
                    Text(verbatim: String(format: "%.1f×", model.project.cursor.size))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            section("Smoothing") {
                HStack {
                    Slider(value: model.binding(\.cursor.smoothing), in: 0...1)
                    Text(model.project.cursor.smoothing < 0.01 ? "Off" : "\(Int((model.project.cursor.smoothing * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
            Toggle("Hide when idle", isOn: model.binding(\.cursor.hidesWhenIdle))
                .help("Fade the cursor out after it rests for 2 seconds")
            section("Click effect") {
                Picker("Click effect", selection: model.binding(\.cursor.clickStyle)) {
                    Text("None").tag(StudioCursorStyle.ClickStyle.none)
                    Text("Ring").tag(StudioCursorStyle.ClickStyle.ring)
                    Text("Filled").tag(StudioCursorStyle.ClickStyle.filled)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Group {
                section("Click color") {
                    HStack(spacing: 6) {
                        ForEach(AnnotationDocument.palette.indices, id: \.self) { index in
                            colorSwatch(StudioColor(AnnotationDocument.palette[index]))
                        }
                    }
                }
                section("Click size") {
                    Slider(value: model.binding(\.cursor.clickSize), in: 0.5...2)
                }
            }
            .disabled(model.project.cursor.clickStyle == .none)
        }
        .disabled(!model.project.cursor.visible)
    }

    private func colorSwatch(_ color: StudioColor) -> some View {
        let selected = model.project.cursor.clickColor == color
        return Button {
            model.edit(\.cursor.clickColor, color)
        } label: {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .frame(width: 18, height: 18)
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
                .overlay {
                    if selected { Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) }
                }
        }
        .buttonStyle(.plain)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
    }
}

/// Play button, the trim track and the time.
private struct StudioTransport: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: model.togglePlayback) {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .keyboardShortcut(.space, modifiers: [])
                .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
                VStack(spacing: 6) {
                    StudioTrimTrack(model: model)
                        .frame(height: 48)
                    StudioZoomTrack(model: model)
                        .frame(height: 24)
                }
            }
            HStack(spacing: 10) {
                Text(verbatim: "\(Self.clock(model.outputTime)) / \(Self.clock(model.timeline.duration))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    model.split()
                } label: {
                    Label("Split", systemImage: "scissors")
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(!model.canSplit)
                .help("Split the clip at the playhead (S or ⌘B)")
                Button {
                    if let index = model.selectedClip { model.deleteClip(index) }
                } label: {
                    Label("Delete Clip", systemImage: "trash")
                }
                .disabled(model.selectedClip == nil || model.timeline.clips.count < 2)
                .help("Cut the selected clip out of the video (Delete)")
                if model.hasCuts {
                    Button("Reset Cuts", action: model.resetClips)
                        .buttonStyle(.link)
                        .font(.callout)
                        .help("Keep the whole recording")
                }
                Spacer()
                Text("Click a clip to select it. Drag its yellow edges to trim it.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .controlSize(.small)
            .background {
                Button("Split", action: model.split)
                    .keyboardShortcut("s", modifiers: [])
                    .disabled(!model.canSplit)
                    .opacity(0)
                    .allowsHitTesting(false)
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

/// The raw recording as a filmstrip. Kept clips have a yellow frame with handles to trim each end, cut parts
/// are dimmed, and the playhead can be dragged anywhere.
private struct StudioTrimTrack: View {
    @ObservedObject var model: StudioEditorModel
    @State private var dragOrigin: Double?

    private let handle: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let duration = max(model.sourceDuration, 0.001)
            let width = proxy.size.width - handle * 2
            let x = { (seconds: Double) in handle + CGFloat(seconds / duration) * width }
            let seconds = { (location: CGFloat) in Double((location - handle) / width) * duration }
            let height = proxy.size.height
            let clips = model.timeline.clips
            ZStack(alignment: .topLeading) {
                filmstrip
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: handle)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { value in
                        let time = seconds(value.location.x)
                        if value.translation == .zero {
                            model.selectedClip = model.clipIndex(at: time)
                            if model.selectedClip != nil { model.selectedZoom = nil }
                        }
                        model.seek(to: time)
                    })
                ForEach(Self.gaps(in: clips, duration: duration), id: \.start) { gap in
                    Color.black.opacity(0.6)
                        .frame(width: max(0, x(gap.end) - x(gap.start)), height: height)
                        .offset(x: x(gap.start))
                        .allowsHitTesting(false)
                }
                ForEach(clips.indices, id: \.self) { index in
                    let clip = clips[index]
                    let selected = model.selectedClip == index
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.yellow, lineWidth: 3)
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color.white, lineWidth: 2)
                                    .padding(3)
                            }
                        }
                        .frame(width: max(0, x(clip.end) - x(clip.start)), height: height)
                        .offset(x: x(clip.start))
                        .allowsHitTesting(false)
                }
                ForEach(clips.indices, id: \.self) { index in
                    let clip = clips[index]
                    trimHandle(leading: true, height: height)
                        .offset(x: x(clip.start) - handle)
                        .gesture(DragGesture().onChanged { value in
                            let origin = dragOrigin ?? clip.start
                            dragOrigin = origin
                            model.setClipStart(index, origin + Double(value.translation.width / width) * duration)
                        }.onEnded { _ in dragOrigin = nil })
                        .help("Drag to trim the start of this clip")
                    trimHandle(leading: false, height: height)
                        .offset(x: x(clip.end))
                        .gesture(DragGesture().onChanged { value in
                            let origin = dragOrigin ?? clip.end
                            dragOrigin = origin
                            model.setClipEnd(index, origin + Double(value.translation.width / width) * duration)
                        }.onEnded { _ in dragOrigin = nil })
                        .help("Drag to trim the end of this clip")
                }
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .frame(width: 3, height: height + 8)
                    .offset(x: x(model.playhead) - 1.5, y: -4)
                    .allowsHitTesting(false)
            }
            .coordinateSpace(name: "track")
        }
    }

    /// The cut parts of the recording, between and around the kept clips.
    static func gaps(in clips: [StudioClip], duration: Double) -> [StudioClip] {
        var gaps: [StudioClip] = []
        var cursor = 0.0
        for clip in clips {
            if clip.start > cursor + 0.001 { gaps.append(StudioClip(start: cursor, end: clip.start)) }
            cursor = max(cursor, clip.end)
        }
        if duration > cursor + 0.001 { gaps.append(StudioClip(start: cursor, end: duration)) }
        return gaps
    }

    private var filmstrip: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                if model.frames.isEmpty {
                    Color.secondary.opacity(0.2)
                } else {
                    ForEach(model.frames.indices, id: \.self) { index in
                        Image(nsImage: model.frames[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width / CGFloat(model.frames.count), height: proxy.size.height)
                            .clipped()
                    }
                }
            }
        }
    }

    private func trimHandle(leading: Bool, height: CGFloat) -> some View {
        UnevenRoundedRectangle(cornerRadii: leading
            ? .init(topLeading: 6, bottomLeading: 6)
            : .init(bottomTrailing: 6, topTrailing: 6), style: .continuous)
            .fill(Color.yellow)
            .frame(width: handle, height: height)
            .overlay {
                Image(systemName: leading ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.black.opacity(0.7))
            }
            .contentShape(Rectangle().inset(by: -6))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }
}

/// Zoom blocks under the filmstrip, on the same time scale. Click to select, drag to move, drag an edge to
/// resize, double-click empty space to add one.
private struct StudioZoomTrack: View {
    @ObservedObject var model: StudioEditorModel
    @State private var dragOrigin: StudioZoom?

    /// Matches the trim handles, so both tracks share one time scale.
    private let inset: CGFloat = 12
    private let edge: CGFloat = 7

    private enum Part { case body, start, end }

    var body: some View {
        GeometryReader { proxy in
            let duration = max(model.sourceDuration, 0.001)
            let width = max(1, proxy.size.width - inset * 2)
            let x = { (seconds: Double) in inset + CGFloat(seconds / duration) * width }
            let height = proxy.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(alignment: .leading) {
                        if model.project.zooms.isEmpty {
                            Text("Double-click to add a zoom")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                        }
                    }
                    .frame(width: width, height: height)
                    .offset(x: inset)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { value in
                        model.addZoom(at: Double((value.location.x) / width) * duration - StudioZoom.addedLength / 2)
                    }.exclusively(before: TapGesture().onEnded { model.selectedZoom = nil }))
                ForEach(model.project.zooms) { zoom in
                    let left = x(zoom.start), right = x(zoom.end)
                    block(zoom, width: max(right - left, 4), height: height)
                        .offset(x: left)
                        .gesture(drag(zoom, part: .body, scale: duration / Double(width)))
                        .overlay(alignment: .leading) { handle(zoom, part: .start, scale: duration / Double(width), height: height).offset(x: left) }
                        .overlay(alignment: .leading) { handle(zoom, part: .end, scale: duration / Double(width), height: height).offset(x: right - edge) }
                }
            }
        }
    }

    private func block(_ zoom: StudioZoom, width: CGFloat, height: CGFloat) -> some View {
        let selected = model.selectedZoom == zoom.id
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.indigo.opacity(selected ? 0.95 : 0.7))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.white : Color.indigo, lineWidth: selected ? 2 : 1)
            }
            .overlay {
                if width > 44 {
                    Label(String(format: "%.2g×", zoom.scale), systemImage: zoom.follows ? "plus.magnifyingglass" : "pin")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectedZoom = zoom.id
                model.selectedClip = nil
                model.tab = .zoom
            }
            .help(zoom.auto ? "Smart Zoom. Drag to move, drag an edge to resize." : "Drag to move, drag an edge to resize.")
    }

    private func handle(_ zoom: StudioZoom, part: Part, scale: Double, height: CGFloat) -> some View {
        Color.clear
            .frame(width: edge, height: height)
            .contentShape(Rectangle())
            .gesture(drag(zoom, part: part, scale: scale))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }

    /// `scale` is seconds per point.
    private func drag(_ zoom: StudioZoom, part: Part, scale: Double) -> some Gesture {
        DragGesture(minimumDistance: 2).onChanged { value in
            let origin = dragOrigin ?? zoom
            dragOrigin = origin
            model.selectedZoom = zoom.id
            model.selectedClip = nil
            let delta = Double(value.translation.width) * scale
            let limit = model.sourceDuration
            var changed = origin
            switch part {
            case .body:
                let start = min(max(0, origin.start + delta), limit - origin.duration)
                changed.start = start
                changed.end = start + origin.duration
            case .start:
                changed.start = min(max(0, origin.start + delta), origin.end - StudioZoom.minimumLength)
            case .end:
                changed.end = max(min(limit, origin.end + delta), origin.start + StudioZoom.minimumLength)
            }
            model.updateZoom(changed)
        }.onEnded { _ in dragOrigin = nil }
    }
}
