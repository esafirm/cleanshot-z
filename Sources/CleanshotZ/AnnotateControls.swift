import AppKit
import SwiftUI

// MARK: - Background panel

/// Right-hand sidebar for the background tool: backdrop, padding, corners, shadow and aspect ratio.
struct BackgroundPanel: View {
    @ObservedObject var document: AnnotationDocument

    private var style: BackgroundStyle { document.background ?? BackgroundStyle() }

    private func update(_ change: (inout BackgroundStyle) -> Void) {
        var style = style
        change(&style)
        document.background = style
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Background").font(.headline)
                    Spacer()
                    Toggle("Show background", isOn: Binding(get: { document.background != nil },
                                                            set: { document.background = $0 ? style : nil }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }

                section("Backdrop") {
                    BackgroundFillGrid(selected: document.background?.fill) { fill in update { $0.fill = fill } }
                }

                section("Padding") {
                    Slider(value: Binding(get: { style.padding }, set: { value in update { $0.padding = value } }), in: 0.02...0.25)
                }
                section("Corner radius") {
                    Slider(value: Binding(get: { style.cornerRadius }, set: { value in update { $0.cornerRadius = value } }), in: 0...0.1)
                }
                Toggle("Shadow", isOn: Binding(get: { style.shadow }, set: { value in update { $0.shadow = value } }))
                section("Aspect ratio") {
                    Picker("Aspect ratio", selection: Binding(get: { style.aspect ?? 0 }, set: { value in update { $0.aspect = value == 0 ? nil : value } })) {
                        ForEach(BackgroundStyle.aspects, id: \.0) { Text($0.0).tag($0.1 ?? 0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .padding(16)
        }
        .frame(width: 236)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
    }
}

/// The backdrop swatches: gradients, the wallpaper and solid colors, four to a row.
struct BackgroundFillGrid: View {
    let selected: BackgroundStyle.Fill?
    let select: (BackgroundStyle.Fill) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(stride(from: 0, to: Self.fills.count, by: 4)), id: \.self) { start in
                HStack(spacing: 8) {
                    ForEach(Self.fills[start..<min(start + 4, Self.fills.count)], id: \.self) { swatch($0) }
                }
            }
        }
    }

    private static let fills: [BackgroundStyle.Fill] = BackgroundStyle.gradients.indices.map { .gradient($0) }
        + [.wallpaper] + BackgroundStyle.solids.indices.map { .solid($0) }

    @ViewBuilder
    private func swatchFill(_ fill: BackgroundStyle.Fill) -> some View {
        switch fill {
        case .gradient(let index):
            let pair = BackgroundStyle.gradients[index]
            LinearGradient(colors: [Color(nsColor: pair.0), Color(nsColor: pair.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .solid(let index):
            Color(nsColor: BackgroundStyle.solids[index])
        case .wallpaper:
            ZStack {
                LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom)
                Image(systemName: "photo").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            }
        }
    }

    private func swatch(_ fill: BackgroundStyle.Fill) -> some View {
        let isSelected = selected == fill
        return Button {
            select(fill)
        } label: {
            swatchFill(fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12))
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                            .padding(-4)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Color picker

/// Hue, saturation, brightness and alpha, the picker's working color.
struct HSBA: Equatable {
    var hue: Double, saturation: Double, brightness: Double, alpha: Double

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        hue = rgb.hueComponent
        saturation = rgb.saturationComponent
        brightness = rgb.brightnessComponent
        alpha = rgb.alphaComponent
    }

    var color: NSColor {
        NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
    }

    var rgb: (r: Int, g: Int, b: Int) {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        return (Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()),
                Int((rgb.blueComponent * 255).rounded()))
    }

    var hex: String {
        let (r, g, b) = rgb
        return String(format: "%02X%02X%02X", r, g, b)
    }

    static func fromHex(_ text: String, alpha: Double) -> HSBA? {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        let color = NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                            blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        return HSBA(color)
    }

    static func fromRGB(_ r: Int, _ g: Int, _ b: Int, alpha: Double) -> HSBA {
        HSBA(NSColor(srgbRed: CGFloat(min(max(r, 0), 255)) / 255, green: CGFloat(min(max(g, 0), 255)) / 255,
                     blue: CGFloat(min(max(b, 0), 255)) / 255, alpha: alpha))
    }
}

/// Toolbar color button that opens CleanShot's color picker: presets and saved colors in two
/// columns, and a color wheel button that opens the full editor beside them.
struct ColorWell: View {
    @ObservedObject var document: AnnotationDocument
    @State private var showsPicker = false

    var body: some View {
        Button {
            showsPicker.toggle()
        } label: {
            Circle()
                .fill(Color(nsColor: document.color))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.2)) }
                .padding(2)
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5) }
                .frame(width: 24, height: 24)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Color")
        .accessibilityLabel("Color")
        .popover(isPresented: $showsPicker, arrowEdge: .bottom) {
            ColorPickerView(document: document)
        }
    }
}

struct ColorPickerView: View {
    @ObservedObject var document: AnnotationDocument
    @State private var expanded: Bool
    @State private var working: HSBA
    @State private var hexText: String
    @AppStorage("savedAnnotationColors") private var savedColors = ""

    init(document: AnnotationDocument, expanded: Bool = false) {
        self.document = document
        _expanded = State(initialValue: expanded)
        let start = HSBA(document.color)
        _working = State(initialValue: start)
        _hexText = State(initialValue: start.hex)
    }

    private var saved: [NSColor] {
        savedColors.split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: "@")
            return HSBA.fromHex(String(parts[0]), alpha: parts.count > 1 ? Double(parts[1]) ?? 1 : 1)?.color
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 10) {
                        ForEach(AnnotationDocument.palette, id: \.self) { swatch($0) }
                    }
                    VStack(spacing: 10) {
                        ForEach(0..<10, id: \.self) { index in
                            if index < saved.count {
                                swatch(saved[index])
                            } else {
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                                    .frame(width: 26, height: 26)
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                HStack(spacing: 10) {
                    Button {
                        withAnimation(Motion.snap) { expanded = true }
                    } label: {
                        Circle()
                            .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                            .overlay(Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center,
                                                                  startRadius: 0, endRadius: 13)))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("More colors")
                    Button {
                        withAnimation(Motion.snap) { expanded = false }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.3)))
                    }
                    .buttonStyle(.plain)
                    .opacity(expanded ? 1 : 0.35)
                    .disabled(!expanded)
                    .help("Fewer colors")
                }
            }
            .padding(12)
            if expanded {
                editor
                    .padding(.vertical, 12)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .onChange(of: document.color) { _, color in
            let next = HSBA(color)
            if next.hex != working.hex || next.alpha != working.alpha { setWorking(next, apply: false) }
        }
    }

    private func swatch(_ color: NSColor) -> some View {
        let selected = HSBA(color).hex == HSBA(document.color).hex && HSBA(color).alpha == HSBA(document.color).alpha
        return Button {
            document.setColor(color)
        } label: {
            Circle()
                .fill(Color(nsColor: color))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
                .overlay {
                    if selected { Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) }
                }
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
    }

    private func setWorking(_ value: HSBA, apply: Bool) {
        working = value
        hexText = value.hex
        if apply { document.setColor(value.color) }
    }

    private var editor: some View {
        VStack(spacing: 14) {
            SaturationBrightnessSquare(working: $working) { setWorking(working, apply: true) }
                .frame(width: 236, height: 168)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 12) {
                VStack(spacing: 10) {
                    TrackSlider(value: $working.hue, onCommit: { setWorking(working, apply: true) }) {
                        LinearGradient(colors: stride(from: 0.0, through: 1, by: 1 / 6).map {
                            Color(hue: $0, saturation: 1, brightness: 1)
                        }, startPoint: .leading, endPoint: .trailing)
                    }
                    TrackSlider(value: $working.alpha, onCommit: { setWorking(working, apply: true) }) {
                        ZStack {
                            Checkerboard()
                            LinearGradient(colors: [Color(nsColor: working.color.withAlphaComponent(0)),
                                                    Color(nsColor: working.color.withAlphaComponent(1))],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                    }
                }
                Circle()
                    .fill(Color(nsColor: working.color))
                    .background(Checkerboard().clipShape(Circle()))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                    .frame(width: 32, height: 32)
            }
            HStack(spacing: 10) {
                VStack(spacing: 3) {
                    TextField("Hex", text: $hexText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 13, weight: .medium).monospaced())
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                        .onSubmit {
                            if let value = HSBA.fromHex(hexText, alpha: working.alpha) { setWorking(value, apply: true) } else { hexText = working.hex }
                        }
                    Text("Hex").font(.caption2).foregroundStyle(.secondary)
                }
                Button {
                    NSColorSampler().show { picked in
                        guard let picked else { return }
                        setWorking(HSBA(picked.withAlphaComponent(working.alpha)), apply: true)
                    }
                } label: {
                    Image(systemName: "eyedropper").font(.system(size: 14)).frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help("Pick a color from the screen")
                .padding(.bottom, 16)
            }
            HStack(spacing: 8) {
                let rgb = working.rgb
                numberField("R", value: rgb.r) { setWorking(.fromRGB($0, rgb.g, rgb.b, alpha: working.alpha), apply: true) }
                numberField("G", value: rgb.g) { setWorking(.fromRGB(rgb.r, $0, rgb.b, alpha: working.alpha), apply: true) }
                numberField("B", value: rgb.b) { setWorking(.fromRGB(rgb.r, rgb.g, $0, alpha: working.alpha), apply: true) }
                numberField("Alpha", value: Int((working.alpha * 100).rounded())) { value in
                    var next = working
                    next.alpha = Double(min(max(value, 0), 100)) / 100
                    setWorking(next, apply: true)
                }
            }
            Divider()
            Button {
                let entry = working.alpha < 1 ? "\(working.hex)@\(working.alpha)" : working.hex
                var entries = savedColors.split(separator: ",").map(String.init).filter { $0 != entry }
                entries.insert(entry, at: 0)
                savedColors = entries.prefix(10).joined(separator: ",")
            } label: {
                Label("Add to My Colors", systemImage: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .foregroundStyle(.white)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
        }
        .frame(width: 236)
    }

    private func numberField(_ title: String, value: Int, commit: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 3) {
            TextField(title, value: Binding(get: { value }, set: commit), format: .number)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Saturation left to right, brightness bottom to top, for the current hue.
private struct SaturationBrightnessSquare: View {
    @Binding var working: HSBA
    let onCommit: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(hue: working.hue, saturation: 1, brightness: 1)
                LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                Circle()
                    .strokeBorder(.white, lineWidth: 2.5)
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
                    .frame(width: 16, height: 16)
                    .position(x: 8 + working.saturation * (proxy.size.width - 16), y: 8 + (1 - working.brightness) * (proxy.size.height - 16))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                working.saturation = min(max((value.location.x - 8) / (proxy.size.width - 16), 0), 1)
                working.brightness = 1 - min(max((value.location.y - 8) / (proxy.size.height - 16), 0), 1)
            }.onEnded { _ in onCommit() })
        }
    }
}

/// A rounded track with a white ring knob, for hue and alpha.
private struct TrackSlider<Track: View>: View {
    @Binding var value: Double
    let onCommit: () -> Void
    @ViewBuilder var track: () -> Track

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                track().clipShape(Capsule())
                Circle()
                    .fill(.clear)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
                    .frame(width: 16, height: 16)
                    .offset(x: value * (proxy.size.width - 16))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = min(max((drag.location.x - 8) / (proxy.size.width - 16), 0), 1)
            }.onEnded { _ in onCommit() })
        }
        .frame(height: 14)
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 4
            for row in 0..<Int(size.height / cell + 1) {
                for column in 0..<Int(size.width / cell + 1) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                 with: .color(.gray.opacity(0.35)))
                }
            }
        }
        .background(Color.white)
    }
}
