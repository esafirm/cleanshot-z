import SwiftUI

enum RecordingFormat { case video, gif }

/// State for the panel that sits under a confirmed recording or scrolling area.
@MainActor
final class ConfirmModel: ObservableObject {
    @Published var purpose: CapturePurpose = .recording
    /// Area size in points.
    @Published var size: CGSize = .zero
    @Published var isWindow = false
    var onSubmit: (Bool) -> Void = { _ in }
    var onResize: (CGSize) -> Void = { _ in }
    var onWholeScreen: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// CleanShot's recording options: a settings grid (size, then audio, camera and pointer toggles)
/// above a list of record actions with their shortcuts.
struct RecordingOptionsView: View {
    @ObservedObject var app: AppController
    @ObservedObject var model: ConfirmModel

    static let size = CGSize(width: 390, height: 300)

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
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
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
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .hudPanel(radius: 22)
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Countdown", selection: $app.recordingCountdown) {
                Text("No Countdown").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0) Second Countdown").tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Hide Desktop Icons", isOn: $app.hideDesktopIcons)
            Divider()
            Button("Recording Settings…") { app.showSettings(page: "Screen Recording") }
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
                actionRow(title: "Record GIF", shortcut: "⌥↩", alternate: true) {
                    Text("GIF")
                        .font(.system(size: 10.5, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.85))
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white))
                }
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                actionRow(title: "Record Video", shortcut: "↩", alternate: false) {
                    Image(systemName: "video.fill").font(.system(size: 17))
                }
            } else {
                actionRow(title: "Start Capture", shortcut: "↩", alternate: false) {
                    Image(systemName: "arrow.down.to.line.compact").font(.system(size: 17, weight: .semibold))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .hudPanel(radius: 22)
    }

    private func actionRow<Icon: View>(title: String, shortcut: String, alternate: Bool,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        Button {
            model.onSubmit(alternate)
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
        Rectangle().fill(.white.opacity(0.1)).frame(width: 1).frame(maxHeight: .infinity)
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
        TextField("", value: Binding {
            Int(model.size[keyPath: side].rounded())
        } set: { value in
            var size = model.size
            size[keyPath: side] = CGFloat(value)
            model.onResize(size)
        }, format: .number.grouping(.never))
        .textFieldStyle(.plain)
        .multilineTextAlignment(.center)
        .font(.system(size: 17, weight: .medium).monospacedDigit())
        .foregroundStyle(.white)
        .frame(width: 64, height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(0.35)))
        .disabled(model.isWindow)
    }
}

/// Lighter fill on hover, dimmed when pressed, faded when disabled.
private struct CellStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(hovering && isEnabled ? 0.07 : 0))
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .onHover { hovering = $0 }
    }
}
