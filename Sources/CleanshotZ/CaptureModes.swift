import Carbon
import AppKit
import ScreenCaptureKit
import SwiftUI
import Vision

// MARK: - OCR

enum TextRecognizer {
    /// Recognized text in reading order, one line per observation.
    static func recognize(_ image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                // Vision's origin is bottom-left, so higher boxes come first.
                let lines = observations
                    .sorted { abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01
                        ? $0.boundingBox.midY > $1.boundingBox.midY
                        : $0.boundingBox.minX < $1.boundingBox.minX }
                    .compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

// MARK: - Scrolling capture

/// Joins frames of a scrolling area into one tall image. Each new frame is matched against the
/// previous one by comparing pixel rows, and only the rows that scrolled into view are kept.
final class ScrollStitcher {
    private let width: Int
    private let height: Int
    /// Columns at the right edge left out of matching, where overlay scroll bars appear.
    private let ignoredColumns: Int
    private var previous: [UInt64]
    private var strips: [CGImage]
    private(set) var totalHeight: Int
    let maxHeight: Int

    init?(first: CGImage, maxHeight: Int = 30_000) {
        width = first.width
        height = first.height
        ignoredColumns = min(first.width / 4, max(16, first.width / 30))
        guard let (bitmap, _) = Self.bitmap(first), let copy = Self.copy(first) else { return nil }
        previous = Self.rowHashes(bitmap, width: width, height: height, ignoring: ignoredColumns)
        strips = [copy]
        totalHeight = height
        self.maxHeight = maxHeight
    }

    var isFull: Bool { totalHeight >= maxHeight }

    /// Adds a frame. Returns true when it brought in new rows.
    @discardableResult
    func add(_ frame: CGImage) -> Bool {
        guard frame.width == width, frame.height == height, !isFull,
              let (bitmap, _) = Self.bitmap(frame) else { return false }
        let hashes = Self.rowHashes(bitmap, width: width, height: height, ignoring: ignoredColumns)
        guard let offset = Self.offset(from: previous, to: hashes) else { return false }
        previous = hashes
        let rows = min(offset, maxHeight - totalHeight)
        guard rows > 0, let strip = frame.cropping(to: CGRect(x: 0, y: height - rows, width: width, height: rows)),
              let copy = Self.copy(strip) else { return false }
        strips.append(copy)
        totalHeight += rows
        return true
    }

    func makeImage() -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: totalHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var top = 0
        for strip in strips {
            // Core Graphics draws from the bottom.
            context.draw(strip, in: CGRect(x: 0, y: totalHeight - top - strip.height, width: width, height: strip.height))
            top += strip.height
        }
        return context.makeImage()
    }

    /// How far the content moved up between two frames, in rows. Nil when they don't overlap
    /// or nothing moved. Rows of a single color match anything, so they don't count toward a match.
    static func offset(from previous: [UInt64], to next: [UInt64]) -> Int? {
        let count = min(previous.count, next.count)
        guard count > 8 else { return nil }
        let minimumOverlap = max(count / 6, 8)
        var best: (offset: Int, score: Double)?
        for offset in 0..<(count - minimumOverlap) {
            var considered = 0, matched = 0
            for row in 0..<(count - offset) {
                let hash = next[row]
                guard hash != uniformRow else { continue }
                considered += 1
                if previous[row + offset] == hash { matched += 1 }
            }
            guard considered >= 6 else { continue }
            let score = Double(matched) / Double(considered)
            if offset == 0 {
                // Nothing scrolled.
                if score > 0.95 { return nil }
                continue
            }
            if score > (best?.score ?? 0.7) { best = (offset, score) }
        }
        return best?.offset
    }

    static let uniformRow: UInt64 = 0

    private static func bitmap(_ image: CGImage) -> ([UInt8], Int)? {
        let bytesPerRow = image.width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? (data, bytesPerRow) : nil
    }

    /// One FNV-1a hash per row, top row first, or `uniformRow` for rows of a single color.
    static func rowHashes(_ bitmap: [UInt8], width: Int, height: Int, ignoring ignored: Int) -> [UInt64] {
        let bytesPerRow = width * 4
        let used = max(1, width - ignored) * 4
        return bitmap.withUnsafeBufferPointer { pixels in
            (0..<height).map { row in
                let start = row * bytesPerRow
                var hash: UInt64 = 0xcbf2_9ce4_8422_2325
                var uniform = true
                let first = (pixels[start], pixels[start + 1], pixels[start + 2])
                var index = start
                while index < start + used {
                    if uniform, (pixels[index], pixels[index + 1], pixels[index + 2]) != first { uniform = false }
                    hash = (hash ^ UInt64(pixels[index])) &* 0x100_0000_01b3
                    hash = (hash ^ UInt64(pixels[index + 1])) &* 0x100_0000_01b3
                    hash = (hash ^ UInt64(pixels[index + 2])) &* 0x100_0000_01b3
                    index += 4
                }
                return uniform ? uniformRow : (hash == uniformRow ? 1 : hash)
            }
        }
    }

    /// A standalone copy, so a cropped strip doesn't keep the whole frame in memory.
    private static func copy(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

@MainActor
final class ScrollingModel: ObservableObject {
    @Published var pixelHeight = 0
    @Published var preview: NSImage?
    @Published var isFull = false
    var onDone: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// Captures an area again and again while the person scrolls, then hands back the stitched image.
@MainActor
final class ScrollingCapture {
    private let display: CGDirectDisplayID
    private let area: CGRect
    private let screen: NSScreen
    private let model = ScrollingModel()
    private var frame: NSPanel?
    private var controls: CapturePanel?
    private var stitcher: ScrollStitcher?
    private var loop: Task<Void, Never>?
    var onFinish: ((CGImage?) -> Void)?

    init(display: CGDirectDisplayID, area: CGRect, screen: NSScreen) {
        self.display = display
        self.area = area
        self.screen = screen
    }

    func start() {
        let screenArea = CGRect(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY,
                                width: area.width, height: area.height)
        // Click-through dimming with a cutout, so scrolling reaches the app underneath.
        let frame = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        frame.isOpaque = false
        frame.backgroundColor = .clear
        frame.hasShadow = false
        frame.ignoresMouseEvents = true
        frame.level = .floating
        frame.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        frame.title = "Scrolling Capture Area"
        frame.contentView = ScrollFrameView(cutout: area)
        frame.setFrame(screen.frame, display: false)
        frame.orderFrontRegardless()
        self.frame = frame

        model.onDone = { [weak self] in self?.finish(cancelled: false) }
        model.onCancel = { [weak self] in self?.finish(cancelled: true) }
        let size = CGSize(width: 420, height: 110)
        let controls = CapturePanel(contentRect: CGRect(origin: .zero, size: size),
                                    styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        controls.isOpaque = false
        controls.backgroundColor = .clear
        controls.hasShadow = false
        controls.level = .floating
        controls.hidesOnDeactivate = false
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        controls.title = "Scrolling Capture"
        let content = FirstMouseHostingView(rootView: ScrollingControlsView(model: model))
        content.sizingOptions = []
        controls.contentView = content
        controls.onKey = { [weak self] event in
            switch Int(event.keyCode) {
            case kVK_Escape: self?.finish(cancelled: true)
            case kVK_Return, kVK_ANSI_KeypadEnter: self?.finish(cancelled: false)
            default: return false
            }
            return true
        }
        let visible = screen.visibleFrame
        var origin = CGPoint(x: screenArea.midX - size.width / 2, y: screenArea.minY - size.height + 10)
        if origin.y < visible.minY { origin.y = min(screenArea.maxY - 10, visible.maxY - size.height) }
        if origin.y < visible.minY { origin.y = visible.minY + 10 }
        controls.setFrameOrigin(origin)
        controls.orderFrontRegardless()
        self.controls = controls

        loop = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        guard let (filter, config) = try? await ScreenCapture.configuration(for: .display(display, area)) else {
            finish(cancelled: true)
            return
        }
        while !Task.isCancelled {
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                if let stitcher {
                    if stitcher.add(image) { publish(stitcher) }
                } else if let stitcher = ScrollStitcher(first: image) {
                    self.stitcher = stitcher
                    publish(stitcher)
                }
            }
            try? await Task.sleep(for: .milliseconds(90))
        }
    }

    private func publish(_ stitcher: ScrollStitcher) {
        model.pixelHeight = stitcher.totalHeight
        model.isFull = stitcher.isFull
        if let image = stitcher.makeImage() {
            model.preview = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        }
    }

    private func finish(cancelled: Bool) {
        guard let onFinish else { return }
        self.onFinish = nil
        loop?.cancel()
        frame?.orderOut(nil)
        controls?.orderOut(nil)
        onFinish(cancelled ? nil : stitcher?.makeImage())
    }
}

private final class ScrollFrameView: NSView {
    let cutout: CGRect

    init(cutout: CGRect) {
        self.cutout = cutout
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: bounds)
        shade.appendRect(cutout)
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.3).setFill()
        shade.fill()
        let outline = NSBezierPath(rect: cutout.insetBy(dx: -1, dy: -1))
        outline.lineWidth = 2
        NSColor.white.setStroke()
        outline.stroke()
    }
}

/// HUD under the scrolling area: a live preview of the stitched image, its height, and Done.
private struct ScrollingControlsView: View {
    @ObservedObject var model: ScrollingModel

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if let preview = model.preview {
                    Image(nsImage: preview).resizable().scaledToFit()
                } else {
                    Image(systemName: "arrow.down").foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 36, height: 48)
            .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isFull ? "Maximum height reached" : "Scroll slowly to capture")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(verbatim: "\(model.pixelHeight) px tall")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
            .foregroundStyle(.white)
            Spacer(minLength: 6)
            Button(action: model.onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(PressableStyle())
            .foregroundStyle(.white)
            .help("Cancel (Esc)")
            Button(action: model.onDone) {
                Text("Done")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .foregroundStyle(.white)
            .help("Finish the capture (Return)")
        }
        .padding(.horizontal, 14)
        .frame(height: 64)
        .hudPanel(radius: 22)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Hide desktop icons

/// Covers the desktop icons with a picture of the wallpaper while capturing, like CleanShot.
/// The covers are the app's own windows, so captures are told to include them.
@MainActor
final class DesktopCover {
    private var windows: [NSWindow] = []

    var isShown: Bool { !windows.isEmpty }

    func show() async {
        guard windows.isEmpty, let content = try? await ScreenCapture.content() else { return }
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        for screen in NSScreen.screens {
            // Screen frame in the top-left-origin coordinates ScreenCaptureKit uses.
            let target = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                                width: screen.frame.width, height: screen.frame.height)
            var image: NSImage?
            if let wallpaper = content.windows.first(where: { $0.windowLayer == desktopLevel && $0.frame.equalTo(target) }) {
                let filter = SCContentFilter(desktopIndependentWindow: wallpaper)
                let config = SCStreamConfiguration()
                config.width = Int(screen.frame.width * screen.backingScaleFactor)
                config.height = Int(screen.frame.height * screen.backingScaleFactor)
                config.showsCursor = false
                if let picture = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                    image = NSImage(cgImage: picture, size: screen.frame.size)
                }
            }
            if image == nil, let url = NSWorkspace.shared.desktopImageURL(for: screen) {
                image = NSImage(contentsOf: url)
            }
            guard let image else { continue }
            let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.title = "Desktop Cover"
            let view = NSImageView(image: image)
            view.imageScaling = .scaleAxesIndependently
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
            ScreenCapture.includedWindowIDs.insert(CGWindowID(window.windowNumber))
        }
        // Give the window server a moment to composite the covers before anything is captured.
        try? await Task.sleep(for: .milliseconds(60))
    }

    func hide() {
        for window in windows {
            ScreenCapture.includedWindowIDs.remove(CGWindowID(window.windowNumber))
            window.orderOut(nil)
        }
        windows.removeAll()
    }
}
