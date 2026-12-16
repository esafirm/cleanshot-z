import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Quick Preview overlay

/// Fixed sizes of the Quick Preview stack. Every card is the same size, whatever the capture's shape.
enum PreviewLayout {
    static let card = CGSize(width: 240, height: 150)
    static let spacing: CGFloat = 10
    /// Room around the cards for their shadow.
    static let margin: CGFloat = 10
    /// Room above the top card for the older captures peeking out behind it.
    static let peek: CGFloat = 6
    /// Gap between the stack and the screen edges. The folded tab sits flush on the bottom edge instead.
    static let inset: CGFloat = 10
    /// The folded stack: a handle sticking up from the bottom screen edge under the card column.
    static let tab = CGSize(width: 200, height: 34)
    /// How far the stack must be slid down to fold away.
    static let collapseDistance: CGFloat = 60
    /// How far a card must be swiped toward the screen edge to close.
    static let dismissDistance: CGFloat = 80

    /// How many cards fit in `height` points.
    static func capacity(height: CGFloat) -> Int {
        max(1, Int((height - 2 * margin - peek + spacing) / (card.height + spacing)))
    }

    /// The panel size for `count` cards, or for the tab when collapsed. The panel's bottom is the screen's
    /// bottom edge, so the stack's size includes the `inset` gap below it.
    static func size(cards count: Int, hidden: Bool, collapsed: Bool) -> CGSize {
        if collapsed { return CGSize(width: tab.width + 2 * margin, height: tab.height + margin) }
        let cards = CGFloat(max(count, 1))
        return CGSize(width: card.width + 2 * margin,
                      height: cards * card.height + (cards - 1) * spacing + 2 * margin + inset + (hidden ? peek : 0))
    }
}

extension PreviewItem {
    var thumbnailImage: NSImage? {
        switch self {
        case let .screenshot(result): result.image
        case let .recording(video): video.thumbnail
        }
    }
}

/// CleanShot's Quick Access overlay: same-size cards stacked in the screen corner, newest at the bottom.
/// Sliding the stack down folds it into a tab.
struct PreviewView: View {
    @ObservedObject var app: AppController

    private var pullProgress: CGFloat { min(app.previewPull / PreviewLayout.collapseDistance, 1) }

    /// Follows the pull up to the fold point, then resists.
    private var pullOffset: CGFloat {
        let pull = app.previewPull, limit = PreviewLayout.collapseDistance
        return pull <= limit ? pull : limit + (pull - limit) * 0.3
    }

    var body: some View {
        // The tab is centered under the card column, so it folds in place while the panel shrinks around it.
        ZStack(alignment: .bottom) {
            if app.previewCollapsed {
                PreviewTab(app: app)
                    .padding([.horizontal, .top], PreviewLayout.margin)
                    .transition(.move(edge: .bottom))
            } else {
                stack
                    .padding(PreviewLayout.margin)
                    .padding(.bottom, PreviewLayout.inset)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.colorScheme, .dark)
        .animation(Motion.snap, value: app.items.map(\.id))
    }

    private var stack: some View {
        let hidden = app.items.count > app.previewCapacity
        let shown = app.shownPreviews.map { ShownPreview(index: $0, item: app.items[$0]) }
        return VStack(spacing: PreviewLayout.spacing) {
            ForEach(shown) { card in
                PreviewCard(app: app, index: card.index, item: card.item, marked: shown.count > 1 && app.itemIndex == card.index)
                    .background(alignment: .top) {
                        if hidden, card.index == shown.first?.index { olderPeek }
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: app.previewOnRight ? .trailing : .leading).combined(with: .opacity)
                    ))
            }
        }
        .padding(.top, hidden ? PreviewLayout.peek : 0)
        .opacity(1 - pullProgress * 0.3)
        .overlay(alignment: .top) {
            pullIndicator
                .offset(y: -34)
                .opacity(pullProgress)
                .allowsHitTesting(false)
        }
        .offset(y: pullOffset)
    }

    /// Older captures that don't fit peek out above the top card.
    private var olderPeek: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return shape.fill(Color(white: 0.22))
            .overlay { shape.strokeBorder(.white.opacity(0.12)) }
            .frame(width: PreviewLayout.card.width * 0.92, height: 20)
            .offset(y: -PreviewLayout.peek)
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            .help("\(app.items.count - app.shownPreviews.count) older captures")
    }

    /// Says the stack is about to fold, and when letting go will fold it.
    private var pullIndicator: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold))
            Text(pullProgress >= 1 ? "Release to hide" : "Slide down to hide")
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Capsule().fill(Color(white: 0.1).opacity(0.92)))
        .overlay(Capsule().strokeBorder(.white.opacity(pullProgress >= 1 ? 0.4 : 0.14)))
        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        .animation(Motion.fade, value: pullProgress >= 1)
    }
}

private struct ShownPreview: Identifiable {
    let index: Int
    let item: PreviewItem
    var id: String { item.id }
}

/// The folded stack: a handle sticking up from the bottom screen edge with a chevron to unfold it.
private struct PreviewTab: View {
    @ObservedObject var app: AppController
    @State private var hovering = false

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous)
        Button(action: app.expandPreview) {
            Chevron()
                .stroke(.black.opacity(0.8), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                .frame(width: 36, height: 9)
                .offset(y: hovering ? -2 : 0)
                .frame(width: PreviewLayout.tab.width, height: PreviewLayout.tab.height)
                .background(shape.fill(Color(white: hovering ? 0.72 : 0.64).opacity(0.94)))
                .overlay { shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.25), radius: 6, y: -1)
                .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityLabel(app.items.count == 1 ? "Show the hidden capture" : "Show \(app.items.count) hidden captures")
        .help(app.items.count == 1 ? "Show Quick Preview" : "Show Quick Preview (\(app.items.count) captures)")
    }

    /// A wide, flat caret pointing up.
    private struct Chevron: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            }
        }
    }
}

/// One capture in the stack. Hovering it makes it the capture that shortcuts and the menu act on.
private struct PreviewCard: View {
    @ObservedObject var app: AppController
    let index: Int
    let item: PreviewItem
    /// Marks the card the keyboard acts on when there are several.
    let marked: Bool
    @State private var hovering = false
    private var showsControls: Bool { hovering || (app.alwaysShowPreviewControls && app.itemIndex == index) }

    /// Follows a sideways swipe toward the screen edge, and resists one away from it.
    private var swipeOffset: CGFloat {
        guard app.itemIndex == index else { return 0 }
        let edge: CGFloat = app.previewOnRight ? 1 : -1, toward = app.previewSwipe * edge
        return (toward >= 0 ? toward : toward * 0.3) * edge
    }

    /// Fades as the swipe nears the point where letting go closes the card.
    private var swipeOpacity: CGFloat {
        let toward = swipeOffset * (app.previewOnRight ? 1 : -1)
        return 1 - min(max(toward, 0) / PreviewLayout.dismissDistance, 1) * 0.5
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            Color(white: 0.08)
            thumbnail
            if showsControls {
                controls.transition(.opacity)
            }
        }
        .frame(width: PreviewLayout.card.width, height: PreviewLayout.card.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(marked ? 0.55 : 0.16), lineWidth: marked ? 1.5 : 1).allowsHitTesting(false) }
        .overlay { shape.stroke(.black.opacity(0.3), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
        .offset(x: swipeOffset)
        .opacity(swipeOpacity)
        .onHover { inside in
            hovering = inside
            if inside { app.selectPreview(index) }
        }
        .animation(Motion.fade, value: showsControls)
        .animation(Motion.fade, value: marked)
        .contextMenu { contextMenu }
    }

    /// The capture fitted inside the card over a blurred fill of itself, so odd shapes don't leave bars.
    @ViewBuilder
    private var thumbnail: some View {
        if let image = item.thumbnailImage {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: PreviewLayout.card.width, height: PreviewLayout.card.height)
                .blur(radius: 16)
                .opacity(0.45)
                .allowsHitTesting(false)
        }
        switch item {
        case let .screenshot(result):
            DragImage(result: result, onDoubleClick: { app.usePreview(.annotate) }, onDrop: dropped)
                .accessibilityLabel("Screenshot, \(Int(result.size.width)) by \(Int(result.size.height)) pixels. Drag to share, double-click to annotate.")
        case let .recording(video):
            ZStack {
                if let image = video.thumbnail {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
                if !showsControls, video.isPlayable {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.45), in: Circle())
                }
                DragImage(file: video.url, preview: video.thumbnail, onDoubleClick: { app.usePreview(.annotate) }, onDrop: dropped)
                    .accessibilityLabel("Recording. Drag to share, double-click to edit.")
            }
        }
    }

    /// A capture dropped into another app is done with, like one copied or saved. Option keeps it, as it does for Copy.
    private func dropped() {
        if !NSEvent.modifierFlags.contains(.option) { app.removePreview(id: item.id) }
    }

    private var controls: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.85)
                .overlay(Color.black.opacity(0.25))
                .allowsHitTesting(false)
            VStack(spacing: 8) {
                switch item {
                case let .screenshot(result):
                    pill("Copy", action: .copy) { app.usePreview(.copy, keep: NSEvent.modifierFlags.contains(.option)) }
                    pill(result.fileURL == nil ? "Save" : "Show in Finder", action: .save) { app.usePreview(.save) }
                case let .recording(video):
                    pill("Play", action: .copy) { app.usePreview(.copy) }.disabled(!video.isPlayable)
                    pill("Show in Finder", action: .save) { app.usePreview(.save) }
                }
            }
            VStack {
                HStack {
                    cornerButton("Close", symbol: "xmark", action: app.removeCurrentPreview)
                    Spacer()
                    HStack(spacing: 6) {
                        if canTrash {
                            cornerButton("Move to Trash", symbol: "trash.fill", action: app.trashCurrent)
                        }
                        if canPin {
                            cornerButton("Pin to the Screen", symbol: "pin.fill", action: app.pinCurrent)
                        }
                    }
                }
                .overlay {
                    cornerButton("Fold to Screen Edge (or slide down)", symbol: "chevron.down", action: app.collapsePreview)
                }
                Spacer()
                HStack(spacing: 6) {
                    if !isGIF {
                        cornerButton(editHelp, symbol: "pencil", action: { app.usePreview(.annotate) })
                    }
                    Spacer(minLength: 4)
                    infoBadge
                    Spacer(minLength: 4)
                    cornerButton("Quick Look (Space)", symbol: "eye.fill", action: app.quickLook)
                }
            }
            .padding(8)
        }
    }

    /// Only a capture saved to its own file has something to trash.
    private var canTrash: Bool { app.trashableFile(for: item) != nil }

    private var canPin: Bool {
        if case let .screenshot(result) = item { result.type != .gif } else { false }
    }

    private var isGIF: Bool {
        if case let .screenshot(result) = item { result.type == .gif } else { false }
    }

    private var editHelp: String {
        let name = if item.isStudio { "Edit in Studio" } else if case .recording = item { "Edit video" } else { "Annotate" }
        return app.bindings[.annotate].map { "\(name) (\($0.glyphs))" } ?? name
    }

    private var infoBadge: some View {
        var text: String
        let bytes: Int?
        switch item {
        case let .screenshot(result):
            text = (result.type == .gif ? "GIF  ·  " : "") + "\(Int(result.size.width)) × \(Int(result.size.height))"
            bytes = result.data.count
        case let .recording(video):
            text = video.durationLabel ?? "MP4"
            bytes = video.fileSize
        }
        if let bytes { text += "  ·  " + Compressor.formatSize(bytes) }
        return Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 4)
            .allowsHitTesting(false)
    }

    private func pill(_ title: String, action: Action, handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 18)
                .frame(minWidth: 76)
                .frame(height: 30)
                .background(Capsule().fill(.white.opacity(0.92)))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .modifier(HoverGrow())
        .accessibilityLabel(title)
        .help(app.bindings[action].map { "\(title) (\($0.glyphs))" } ?? title)
    }

    private func cornerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.black.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.88)))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .modifier(HoverGrow(scale: 1.12))
        .accessibilityLabel(title)
        .help(title)
    }

    /// CleanShot's Quick Access menu.
    @ViewBuilder
    private var contextMenu: some View {
        switch item {
        case let .screenshot(result):
            if result.type != .gif {
                Button("Open Annotation Tool…", systemImage: "pencil") { app.usePreview(.annotate) }
                Button("Pin to the Screen", systemImage: "pin.fill", action: app.pinCurrent)
                Button("Rotate Left", systemImage: "rotate.left.fill", action: app.rotateCurrentLeft)
                Divider()
            }
        case .recording:
            Button("Open Video Editor…", systemImage: "film") { app.usePreview(.annotate) }
            Divider()
        }
        Button("Quick Look", action: app.quickLook)
        Divider()
        Button("Show in Finder", action: app.showCurrentInFinder)
        Menu("Open With") {
            ForEach(app.openWithApps, id: \.self) { url in
                Button {
                    app.openCurrent(with: url)
                } label: {
                    Label { Text(OpenWith.name(url)) } icon: { Image(nsImage: OpenWith.icon(url)) }
                }
            }
        }
        Button("Open in Mail…", action: app.mailCurrent)
        Divider()
        Button("Fold to Screen Edge", action: app.collapsePreview)
        Button("Temporarily Hide", action: app.hidePreview)
        if canTrash {
            Button("Move to Trash", action: app.trashCurrent)
        }
        Button("Close", action: app.removeCurrentPreview)
    }
}

/// Shows `image` and drags the capture out as `file`. With no image it's a clear area over the card.
private struct DragImage: NSViewRepresentable {
    let image: NSImage?
    let file: () throws -> URL
    var onDoubleClick: (() -> Void)?
    /// Runs when another app or Finder takes the drop.
    var onDrop: (() -> Void)?

    init(result: CaptureResult, onDoubleClick: (() -> Void)? = nil, onDrop: (() -> Void)? = nil) {
        image = result.image
        file = result.temporaryFile
        self.onDoubleClick = onDoubleClick
        self.onDrop = onDrop
    }

    init(file url: URL, preview: NSImage?, onDoubleClick: (() -> Void)? = nil, onDrop: (() -> Void)? = nil) {
        image = nil
        file = { url }
        self.onDoubleClick = onDoubleClick
        self.onDrop = onDrop
        dragImage = preview
    }

    /// What follows the pointer when it isn't `image`.
    private var dragImage: NSImage?

    func makeNSView(context: Context) -> DragImageView { DragImageView() }

    func updateNSView(_ view: DragImageView, context: Context) {
        view.file = file
        view.dragImage = image ?? dragImage
        view.onDoubleClick = onDoubleClick
        view.onDrop = onDrop
        view.image = image
    }
}

private final class DragImageView: NSImageView, NSDraggingSource {
    var file: (() throws -> URL)?
    var dragImage: NSImage?
    var onDoubleClick: (() -> Void)?
    var onDrop: (() -> Void)?

    init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 { onDoubleClick?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let url = try? file?() else { return }
        beginDraggingSession(with: [fileDragItem(url, image: dragImage, frame: bounds)], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    /// A drop that nothing took ends with no operation, and the card stays.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { onDrop?() }
    }
}

/// Drags a file by its URL. A file promise only reaches apps built on AppKit, so browsers and apps built on
/// Chromium or Electron ignored the drop. Every app takes a file URL, and Finder copies the file.
@MainActor
func fileDragItem(_ url: URL, image: NSImage?, frame: CGRect) -> NSDraggingItem {
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(frame, contents: image ?? NSWorkspace.shared.icon(forFile: url.path))
    return item
}
