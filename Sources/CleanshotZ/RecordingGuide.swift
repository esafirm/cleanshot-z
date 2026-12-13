import AppKit
import ScreenCaptureKit

/// Dims the screen around the area or window being recorded and outlines it, so it's clear what the video
/// shows. Display recordings leave this app's windows out and a window recording only sees its window, so
/// the guide never shows up in the video. Clicks go through it to the apps underneath.
@MainActor
final class RecordingGuide {
    private let panel: CapturePanel
    private let view = GuideView()
    private let windowID: CGWindowID?
    private var tracking: Timer?

    /// Returns nil for a full-screen recording, which needs no guide.
    init?(source: CaptureSource, screen: NSScreen?) {
        let area: CGRect
        switch source {
        case .display(_, nil):
            return nil
        case let .display(_, region?):
            guard let screen = screen ?? NSScreen.atPointer else { return nil }
            area = CGRect(x: screen.frame.minX + region.minX, y: screen.frame.maxY - region.maxY,
                          width: region.width, height: region.height)
            windowID = nil
        case let .window(window):
            area = Self.cocoa(window.frame)
            windowID = window.windowID
        }
        // Below the recording controls, the camera bubble and other floating panels.
        panel = CapturePanel.overlay(.zero, title: "Recording Guide", level: NSWindow.Level(NSWindow.Level.floating.rawValue - 1),
                                     behavior: windowID == nil ? NSPanel.everySpace : NSPanel.activeSpace)
        panel.ignoresMouseEvents = true
        panel.contentView = view
        place(area)
    }

    func show() {
        panel.fadeIn()
        guard let windowID else { return }
        // A window can move or resize while it's recorded, so the guide follows it.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow(windowID) }
        }
        RunLoop.main.add(timer, forMode: .common)
        tracking = timer
    }

    func close() {
        tracking?.invalidate()
        tracking = nil
        panel.fadeOut { [panel] in panel.close() }
    }

    /// Covers the screen holding most of `area` and cuts the hole for it.
    private func place(_ area: CGRect) {
        let screen = NSScreen.screens.max { $0.frame.intersection(area).area < $1.frame.intersection(area).area }
        guard let frame = screen?.frame else { return }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        view.hole = area.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    private func follow(_ id: CGWindowID) {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return }
        // Hidden while the window is minimized or on another Space.
        let onScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
        panel.alphaValue = onScreen ? 1 : 0
        if onScreen { place(Self.cocoa(frame)) }
    }

    /// Converts a frame from window server coordinates, which start at the top left of the main display.
    private static func cocoa(_ frame: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// Dims everything but `hole` and draws a white outline around it.
private final class GuideView: NSView {
    var hole: CGRect = .zero {
        didSet { if hole != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        dim.append(NSBezierPath(rect: hole))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        dim.fill()
        // A dark hairline outside the white one keeps the outline visible on light content.
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let shade = NSBezierPath(rect: hole.insetBy(dx: -2.5, dy: -2.5))
        shade.lineWidth = 1
        shade.stroke()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let outline = NSBezierPath(rect: hole.insetBy(dx: -1, dy: -1))
        outline.lineWidth = 2
        outline.stroke()
    }
}
