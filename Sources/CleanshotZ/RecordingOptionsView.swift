import SwiftUI

enum RecordingFormat {
    case video, gif, studio

    /// Return starts `primary`. Option-Return records a GIF, and Command-Return the other of video and Studio.
    init(modifiers: NSEvent.ModifierFlags, primary: Self) {
        if modifiers.contains(.option) {
            self = .gif
        } else if modifiers.contains(.command) {
            self = primary == .studio ? .video : .studio
        } else {
            self = primary
        }
    }
}

/// State for the panel that sits under a confirmed recording or scrolling area.
@MainActor
final class ConfirmModel: ObservableObject {
    @Published var purpose: CapturePurpose = .recording
    /// Area size in points.
    @Published var size: CGSize = .zero
    /// Pixels per point on the area's screen. The wells show pixels, like the selection badge.
    var scale: CGFloat = 2
    @Published var isWindow = false
    /// What Return records: video, or Studio when the Studio shortcut opened the selection.
    @Published var primary: RecordingFormat = .video
    var onSubmit: (RecordingFormat) -> Void = { _ in }
    var onResize: (CGSize) -> Void = { _ in }
    var onWholeScreen: () -> Void = {}
}

/// CleanShot's recording options: a settings grid (size, then audio, camera and pointer toggles)
/// above a list of record actions with their shortcuts.
struct RecordingOptionsView: View {
    @ObservedObject var app: AppController
    @ObservedObject var model: ConfirmModel

    static let size = CGSize(width: 390, height: 353)

    var body: some View {
        VStack(spacing: 12) {
            settings
            actions
        }
        .frame(width: 338)
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    private var settings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if model.purpose == .recording {
                    optionsMenu
                        .frame(width: 66)
                    cellDivider
                }
                HStack(spacing: 7) {
                    well(\.width)
                    Text(verbatim: "×").foregroundStyle(.white.opacity(0.55))
                    well(\.height)
                }
                .frame(maxWidth: .infinity)
                cellDivider
                Button(action: model.onWholeScreen) {
                    cellIcon("arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(CellStyle())
                .frame(width: 66)
                .disabled(model.isWindow)
                .help("Use the whole screen")
            }
            .frame(height: 52)
            if model.purpose == .recording {
                Rectangle().fill(HUD.divider).frame(height: 1)
                HStack(spacing: 0) {
                    toggle("mic", off: "mic.slash", value: $app.microphone, help: "Record the microphone")
                    cellDivider
                    toggle("speaker.wave.2", off: "speaker.slash", value: $app.systemAudio, help: "Record system audio")
                    cellDivider
                    toggle("video", off: "video.slash", value: $app.camera, help: "Show your camera in a bubble")
                    cellDivider
                    toggle("cursorarrow.click.2", off: "cursorarrow.click", value: $app.showsClicks, help: "Highlight clicks")
                        .disabled(!app.showsCursor)
                    cellDivider
                    toggle("cursorarrow", off: "cursorarrow.slash", value: $app.showsCursor, help: "Show the pointer")
                }
                .frame(height: 52)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HUD.stackRadius, style: .continuous))
        .hudPanel(radius: HUD.stackRadius)
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Countdown", selection: $app.recordingCountdown) {
                Text("No Countdown").tag(0)
                ForEach(CaptureOptions.delays, id: \.self) { Text("\($0) Second Countdown").tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Hide Desktop Icons", isOn: $app.hideDesktopIcons)
            Toggle("Hide Notifications", isOn: $app.hidesNotifications)
            Picker("Show Keystrokes", selection: $app.keystrokes) {
                ForEach(KeystrokeMode.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Button("Recording Settings…") { app.showSettings(page: .recording) }
        } label: {
            cellIcon("slider.vertical.3")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Options")
    }

    private var actions: some View {
        VStack(spacing: 0) {
            if model.purpose == .recording {
                actionRow(title: "Record GIF", shortcut: "⌥↩", format: .gif) {
                    Text("GIF")
                        .font(.system(size: 10.5, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.85))
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white))
                }
                Rectangle().fill(HUD.divider).frame(height: 1)
                actionRow(title: "Record Video", shortcut: shortcut(for: .video), format: .video) {
                    Image(systemName: "video.fill").font(.system(size: 17))
                }
                Rectangle().fill(HUD.divider).frame(height: 1)
                actionRow(title: "Record in Studio Mode", shortcut: shortcut(for: .studio), format: .studio) {
                    Image(systemName: "sparkles.tv").font(.system(size: 17))
                }
            } else {
                actionRow(title: "Start Capture", shortcut: "↩", format: .video) {
                    Image(systemName: "arrow.down.to.line.compact").font(.system(size: 17, weight: .semibold))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HUD.stackRadius, style: .continuous))
        .hudPanel(radius: HUD.stackRadius)
    }

    private func shortcut(for format: RecordingFormat) -> String {
        format == model.primary ? "↩" : "⌘↩"
    }

    private func actionRow<Icon: View>(title: String, shortcut: String, format: RecordingFormat,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        Button {
            model.onSubmit(format)
        } label: {
            HStack(spacing: 14) {
                icon().frame(width: 28)
                Text(title).font(.system(size: 16, weight: .medium))
                Spacer(minLength: 8)
                Text(shortcut)
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(CellStyle())
    }

    private var cellDivider: some View {
        Rectangle().fill(HUD.divider).frame(width: 1).frame(maxHeight: .infinity)
    }

    private func cellIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18))
            .foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private func toggle(_ on: String, off: String, value: Binding<Bool>, help: String) -> some View {
        Button {
            value.wrappedValue.toggle()
        } label: {
            Image(systemName: value.wrappedValue ? on : off)
                .font(.system(size: 18))
                .foregroundStyle(.white.opacity(value.wrappedValue ? 1 : 0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(CellStyle())
        .accessibilityLabel(help)
        .accessibilityValue(value.wrappedValue ? "On" : "Off")
        .help("\(help): \(value.wrappedValue ? "on" : "off")")
    }

    private func well(_ side: WritableKeyPath<CGSize, CGFloat>) -> some View {
        SizeWell(value: Binding {
            Int((model.size[keyPath: side] * model.scale).rounded())
        } set: { pixels in
            var size = model.size
            size[keyPath: side] = (CGFloat(pixels) / model.scale).rounded()
            model.onResize(size)
        })
        .disabled(model.isWindow)
    }
}

