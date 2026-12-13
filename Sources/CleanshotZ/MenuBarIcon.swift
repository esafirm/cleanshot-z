import AppKit

/// The menu bar icon, drawn after the app icon: a folded Z inside viewfinder corners. While recording,
/// a dot takes the Z's place. Template images, so macOS tints them for the menu bar.
enum MenuBarIcon {
    static let idle = make(recording: false)
    static let recording = make(recording: true)

    private static func make(recording: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            corners().stroke()
            if recording {
                NSBezierPath(ovalIn: CGRect(x: 5, y: 5, width: 8, height: 8)).fill()
            } else {
                z().fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = recording ? "Cleanshot Z, recording" : "Cleanshot Z"
        return image
    }

    private static func corners() -> NSBezierPath {
        let path = NSBezierPath()
        let low: CGFloat = 1.25, high: CGFloat = 16.75, arm: CGFloat = 4
        for (x, y, dx, dy) in [(low, low, 1.0, 1.0), (high, low, -1.0, 1.0), (low, high, 1.0, -1.0), (high, high, -1.0, -1.0)] {
            path.move(to: CGPoint(x: x, y: y + dy * arm))
            path.line(to: CGPoint(x: x, y: y))
            path.line(to: CGPoint(x: x + dx * arm, y: y))
        }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// The Z with slanted bar ends, like the paper strip in the app icon.
    private static func z() -> NSBezierPath {
        let points: [CGPoint] = [
            CGPoint(x: 5.6, y: 13), CGPoint(x: 13.6, y: 13),
            CGPoint(x: 9.0, y: 7.2), CGPoint(x: 13.4, y: 7.2),
            CGPoint(x: 12.4, y: 5), CGPoint(x: 4.4, y: 5),
            CGPoint(x: 9.0, y: 10.8), CGPoint(x: 4.6, y: 10.8),
        ]
        let path = NSBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach(path.line(to:))
        path.close()
        return path
    }
}
