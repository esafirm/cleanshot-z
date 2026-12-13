import AppKit
import SwiftUI

/// Takes the first click even when the app isn't active, so HUD buttons work in one click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - HUD building blocks

/// Values shared by the on-screen controls so every panel matches.
enum HUD {
    /// Corner radius of a one-row bar, and of the taller stacked panels.
    static let radius: CGFloat = 20
    static let stackRadius: CGFloat = 22
    static let divider = Color.white.opacity(0.12)
    static let hover = Color.white.opacity(0.08)
    /// Sunken fields such as the size wells.
    static let well = Color.black.opacity(0.35)
    static let wellRadius: CGFloat = 9
    /// System red, like the menu bar icon while recording. On the dark HUD it resolves to (1, 0.27, 0.23).
    static let red = Color(nsColor: .systemRed)
}

extension View {
    /// Neutral dark glass used by every on-screen control: graphite fill over a blur,
    /// a light top edge, a dark outer hairline and a soft drop shadow.
    func hudPanel(radius: CGFloat = HUD.radius) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color(white: 0.12).opacity(0.8)))
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.05)],
                                              startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
        .overlay { shape.stroke(.black.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Grows a control a little while the pointer is over it.
struct HoverGrow: ViewModifier {
    var scale: CGFloat = 1.04
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
    }
}

struct HUDButton: View {
    let title: String
    let symbol: String
    var selected = false
    var tint: Color = .white
    var selectedFill: Color = .white.opacity(0.16)
    var width: CGFloat = 78
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(tint)
                    .frame(height: 24)
                Text(title)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(hovering || selected ? 1 : 0.82))
            .frame(width: width, height: 62)
            .background {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? selectedFill : hovering ? HUD.hover : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct HUDDivider: View {
    var body: some View {
        Rectangle().fill(HUD.divider).frame(width: 1, height: 36).padding(.horizontal, 6)
    }
}

// MARK: - Capture picker (All-In-One bar)

/// CleanShot's All-In-One bar: capture modes in one panel, the area size and shape in a second.
struct PickerView: View {
    @ObservedObject var app: AppController

    var body: some View {
        HStack(spacing: 10) {
            modes
            sizePanel
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private var modes: some View {
        HStack(spacing: 2) {
            mode("Area", symbol: "viewfinder", key: "A") { app.begin(.area) }
            mode("Fullscreen", symbol: "display", key: "F") { app.begin(.fullscreen) }
            mode("Window", symbol: "macwindow", key: "W") { app.begin(.window) }
            mode("Scrolling", symbol: "arrow.down", key: "S") { app.begin(.area, purpose: .scrolling) }
            timer
            HUDDivider()
            mode("OCR", symbol: "textformat", key: "O") { app.begin(.area, purpose: .ocr) }
            HUDDivider()
            mode("Recording", symbol: "video", key: "R") { app.begin(.area, purpose: .recording) }
                .disabled(app.isRecording)
        }
        .padding(7)
        .hudPanel()
    }

    /// Self-timer for the next screenshot. Shows the delay when one is set.
    private var timer: some View {
        Menu {
            Picker("Self-Timer", selection: $app.selfTimer) {
                Text("Off").tag(0)
                ForEach(CaptureOptions.delays, id: \.self) { Text("\($0) Seconds").tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HUDButton(title: app.selfTimer == 0 ? "Timer" : "\(app.selfTimer)s", symbol: "timer",
                      selected: app.selfTimer > 0, width: 84) {}
                .allowsHitTesting(false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Self-timer for screenshots (T)")
    }

    private func mode(_ title: String, symbol: String, key: String, action: @escaping () -> Void) -> some View {
        HUDButton(title: title, symbol: symbol, width: 84, action: action)
            .help("\(title) (\(key))")
    }

    /// Size wells and the aspect menu. The wells show the previous area until a fixed size is typed.
    private var sizePanel: some View {
        HStack(spacing: 8) {
            SizeWell(value: sizeBinding(\.width))
                .help("Width in pixels. Type a size to capture a fixed area.")
            Text(verbatim: "×").font(.system(size: 15)).foregroundStyle(.white.opacity(0.55))
            SizeWell(value: sizeBinding(\.height))
                .help("Height in pixels. Type a size to capture a fixed area.")
            HUDDivider()
            Menu {
                Picker("Shape", selection: $app.selectionAspect) {
                    ForEach(CaptureOptions.shapes, id: \.tag) { Text($0.title).tag($0.tag) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Button("Capture Previous Area (P)", action: app.capturePreviousArea)
                    .disabled(app.lastArea == nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "crop").font(.system(size: 19))
                    if app.selectionAspect != "free" {
                        Text(app.selectionAspect == "fixed" ? "Fixed" : app.selectionAspect)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).opacity(0.7)
                }
                .foregroundStyle(.white.opacity(0.9))
                .frame(height: 62)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Area shape and previous area")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .hudPanel()
    }

    /// Shown in pixels like the selection badge. The stored sizes are points.
    private func sizeBinding(_ side: WritableKeyPath<CGSize, CGFloat>) -> Binding<Int> {
        let scale = NSScreen.atPointer?.backingScaleFactor ?? 2
        return Binding {
            let size = app.selectionAspect == "fixed" ? app.fixedSize : (app.lastArea?.rect.size ?? app.fixedSize)
            return Int((size[keyPath: side] * scale).rounded())
        } set: { pixels in
            var size = app.selectionAspect == "fixed" ? app.fixedSize : (app.lastArea?.rect.size ?? app.fixedSize)
            size[keyPath: side] = (CGFloat(min(max(pixels, 10), 20_000)) / scale).rounded()
            app.fixedSize = size
            app.selectionAspect = "fixed"
        }
    }
}

/// A dark numeric well, like the width and height fields in CleanShot's bar.
struct SizeWell: View {
    @Binding var value: Int

    var body: some View {
        TextField("", value: $value, format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 17, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: 66, height: 36)
            .background(RoundedRectangle(cornerRadius: HUD.wellRadius, style: .continuous).fill(HUD.well))
    }
}

// MARK: - Recording controls

/// CleanShot's compact black pill: stop and timer, then pause, restart and delete, split by dividers.
struct RecordingControlsView: View {
    @ObservedObject var app: AppController

    var body: some View {
        let phase = app.recordingPhase
        HStack(spacing: 0) {
            Button(action: app.stopRecording) {
                HStack(spacing: 9) {
                    ZStack {
                        Circle().strokeBorder(stopColor(phase), lineWidth: 2)
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(stopColor(phase)).frame(width: 8, height: 8)
                    }
                    .frame(width: 22, height: 22)
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(label(for: phase))
                            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(stopColor(phase))
                            .contentTransition(.numericText())
                    }
                    .frame(minWidth: 40, alignment: .leading)
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(phase == .stopping)
            .accessibilityLabel(phase == .starting && !app.recordingHasStarted ? "Cancel recording" : "Stop recording")
            .help(phase == .starting && !app.recordingHasStarted ? "Cancel recording" : "Stop and save the recording")

            divider
            segment(phase == .paused ? "play.fill" : "pause.fill",
                    title: phase == .paused ? "Resume recording" : "Pause recording",
                    action: phase == .paused ? app.resumeRecording : app.pauseRecording)
                .disabled(phase != .recording && phase != .paused)
            divider
            segment("arrow.counterclockwise", title: "Restart recording", action: app.restartRecording)
                .disabled(phase != .recording && phase != .paused)
            divider
            segment("trash", title: "Delete recording", action: app.deleteRecording)
                .disabled(phase == .stopping)
        }
        .frame(height: 44)
        .background {
            Capsule(style: .continuous).fill(Color(white: 0.08))
                .overlay { Capsule(style: .continuous).strokeBorder(.white.opacity(0.1)) }
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(Motion.fade, value: phase)
    }

    private var divider: some View {
        Rectangle().fill(HUD.divider).frame(width: 1).frame(maxHeight: .infinity)
    }

    private func segment(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(CellStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func stopColor(_ phase: Recording.Phase?) -> Color {
        switch phase {
        case .recording: HUD.red
        case .paused: .orange
        default: .white.opacity(0.7)
        }
    }

    private func label(for phase: Recording.Phase?) -> String {
        switch phase {
        case .starting where !app.recordingHasStarted: "Starting…"
        case .stopping: "Saving…"
        default: app.recordingElapsed
        }
    }
}

/// Lighter fill on hover, dimmed when pressed, faded when disabled.
struct CellStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .background(hovering && isEnabled ? HUD.hover : .clear)
            .onHover { hovering = $0 }
    }
}

// MARK: - Countdown

@MainActor
final class CountdownModel: ObservableObject {
    let total: Int
    @Published var remaining: Int
    @Published var progress: Double = 0

    init(total: Int) {
        self.total = total
        remaining = total
    }
}

/// Big number with a draining ring, shown before a timed screenshot or a recording starts.
struct CountdownView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: 1 - model.progress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(verbatim: "\(model.remaining)")
                    .font(.system(size: 54, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(countsDown: true))
            }
            .frame(width: 104, height: 104)
            Text("Esc to cancel")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 8)
        }
        .padding(22)
        .hudPanel(radius: 28)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(Motion.snap, value: model.remaining)
    }
}

// MARK: - Toast

/// Short confirmation pill, like CleanShot's "Text copied" notice.
struct ToastView: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .frame(maxWidth: 360)
        .hudPanel(radius: 24)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Export compression

/// Export setting shared by Annotate and the video editor. Off exports at full quality.
struct CompressionControl: View {
    @Binding var enabled: Bool
    @Binding var reduction: Double
    /// Size of the export without compression, when known, to estimate the result.
    var originalBytes: Int?
    let note: String
    @State private var showsOptions = false

    private let presets: [(String, Double)] = [("Light", 0.25), ("Medium", 0.5), ("Strong", 0.75)]
    private var percent: Int { Int((reduction * 100).rounded()) }

    var body: some View {
        Button {
            showsOptions.toggle()
        } label: {
            Label(enabled ? "Compressed −\(percent)%" : "Full quality", systemImage: "arrow.down.right.and.arrow.up.left")
                .monospacedDigit()
        }
        .help("Export compression")
        .popover(isPresented: $showsOptions, arrowEdge: .top) { options }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                Text("Compress on export").font(.headline)
            }
            .toggleStyle(.switch)
            Group {
                HStack {
                    Picker("Preset", selection: $reduction.fivePercentSteps) {
                        ForEach(presets, id: \.1) { Text($0.0).tag($0.1) }
                        if !presets.contains(where: { $0.1 == reduction }) {
                            Text("Custom").tag(reduction)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(verbatim: "−\(percent)%")
                        .font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 48, alignment: .trailing)
                }
                Slider(value: $reduction.fivePercentSteps, in: 0.1...0.9) {
                    Text("Reduce size by")
                } minimumValueLabel: {
                    Text("10%").font(.caption2)
                } maximumValueLabel: {
                    Text("90%").font(.caption2)
                }
                .labelsHidden()
                if let originalBytes {
                    Text("About \(Compressor.formatSize(Int(Double(originalBytes) * (1 - reduction)))) instead of \(Compressor.formatSize(originalBytes))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }
}
