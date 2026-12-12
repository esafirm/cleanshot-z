import CoreGraphics
import Foundation

/// Maps time in the edited video (output time) to time in `screen.mp4` (source time) across the kept clips.
struct StudioTimeline: Equatable {
    /// The kept clips, inside the recording and in order. Never empty.
    let clips: [StudioClip]

    /// Shortest clip kept, in seconds.
    static let minimumClip = 0.1

    init(clips: [StudioClip], sourceDuration: Double) {
        let kept = clips.compactMap { clip -> StudioClip? in
            let start = max(0, clip.start), end = min(sourceDuration, clip.end)
            return end - start >= Self.minimumClip ? StudioClip(start: start, end: end) : nil
        }
        self.clips = kept.isEmpty ? [StudioClip(start: 0, end: max(sourceDuration, Self.minimumClip))] : kept
    }

    var duration: Double { clips.reduce(0) { $0 + $1.duration } }

    /// Source time shown at `output`. Times past the end show the last frame.
    func sourceTime(output: Double) -> Double {
        var offset = 0.0
        for clip in clips {
            if output < offset + clip.duration { return clip.start + max(0, output - offset) }
            offset += clip.duration
        }
        return clips[clips.count - 1].end
    }

    /// Output time showing `source`, or nil when that part was cut.
    func outputTime(source: Double) -> Double? {
        var offset = 0.0
        for clip in clips {
            if source >= clip.start, source <= clip.end { return offset + source - clip.start }
            offset += clip.duration
        }
        return nil
    }

    /// The nearest source time that is kept.
    func nearestKept(source: Double) -> Double {
        if outputTime(source: source) != nil { return source }
        let edges = clips.flatMap { [$0.start, $0.end] }
        return edges.min { abs($0 - source) < abs($1 - source) } ?? source
    }
}

/// Where things go on the canvas. Sizes are in pixels of the rendered video, with the origin at the bottom left
/// like Core Image.
struct StudioLayout: Equatable {
    var renderSize: CGSize
    /// Where the screen is drawn.
    var screen: CGRect
    var cornerRadius: CGFloat

    /// The canvas for a recording of `video` pixels, before it's scaled to a render size.
    static func canvas(video: CGSize, background: StudioBackground) -> CGSize {
        guard background.visible else { return video }
        let pad = background.padding * max(video.width, video.height)
        var size = CGSize(width: video.width + pad * 2, height: video.height + pad * 2)
        if let ratio = background.aspect.ratio {
            if size.width / size.height < ratio {
                size.width = size.height * ratio
            } else {
                size.height = size.width / ratio
            }
        }
        return size
    }

    /// `size` scaled down to fit a box given as long side by short side, turned to match its orientation.
    /// Sides are even, which video encoders need.
    static func fit(_ size: CGSize, in box: (Double, Double)) -> CGSize {
        let (long, short) = box
        let bounds = size.width >= size.height ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: max(2, (size.width * scale / 2).rounded() * 2), height: max(2, (size.height * scale / 2).rounded() * 2))
    }

    init(video: CGSize, background: StudioBackground, box: (Double, Double)) {
        let canvas = Self.canvas(video: video, background: background)
        let render = Self.fit(canvas, in: box)
        let scale = min(render.width / canvas.width, render.height / canvas.height)
        let screenSize: CGSize
        if background.visible {
            // The screen keeps its padding on every side, then fits inside what's left.
            let pad = background.padding * max(video.width, video.height) * scale
            let room = CGSize(width: render.width - pad * 2, height: render.height - pad * 2)
            let fit = min(room.width / video.width, room.height / video.height)
            screenSize = CGSize(width: video.width * fit, height: video.height * fit)
        } else {
            screenSize = render
        }
        renderSize = render
        screen = CGRect(x: (render.width - screenSize.width) / 2, y: (render.height - screenSize.height) / 2,
                        width: screenSize.width, height: screenSize.height)
        cornerRadius = background.visible ? background.cornerRadius * min(screenSize.width, screenSize.height) : 0
    }

    /// A point on the recording, in pixels from its top left, on the canvas.
    func canvasPoint(videoPixel point: CGPoint, video: CGSize) -> CGPoint {
        let scale = screen.width / video.width
        return CGPoint(x: screen.minX + point.x * scale, y: screen.maxY - point.y * scale)
    }
}

extension StudioEventLog {
    /// The cursor position at `time`, in points from the top left of the recording, between the nearest samples.
    func cursorPosition(at time: Double) -> CGPoint? {
        guard let first = cursor.first, let last = cursor.last else { return nil }
        if time <= first.t { return CGPoint(x: first.x, y: first.y) }
        if time >= last.t { return CGPoint(x: last.x, y: last.y) }
        var low = 0, high = cursor.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if cursor[middle].t <= time { low = middle } else { high = middle }
        }
        let a = cursor[low], b = cursor[high]
        let share = b.t > a.t ? (time - a.t) / (b.t - a.t) : 0
        return CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
    }

    /// The id of the cursor image showing at `time`.
    func cursorShape(at time: Double) -> String? {
        cursorShapes.last { $0.t <= time }?.id ?? cursorShapes.first?.id
    }

    /// Presses still animating at `time`, with how far along their animation is, 0 to 1.
    func activeClicks(at time: Double, duration: Double = StudioEventLog.clickDuration) -> [(click: Click, progress: Double)] {
        clicks.compactMap { click in
            guard click.down, time >= click.t, time < click.t + duration else { return nil }
            return (click, (time - click.t) / duration)
        }
    }

    /// How long a click effect plays, in seconds.
    static let clickDuration = 0.45
}

/// Edits to the kept clips. Each returns the new clips, or nil when the edit isn't possible.
extension StudioTimeline {
    /// Splits the clip under `source` in two. Both halves have to be at least `minimum` long.
    func splitting(at source: Double, minimum: Double) -> [StudioClip]? {
        guard let index = clips.firstIndex(where: { source >= $0.start && source <= $0.end }) else { return nil }
        let clip = clips[index]
        guard source - clip.start >= minimum, clip.end - source >= minimum else { return nil }
        var result = clips
        result.replaceSubrange(index...index, with: [StudioClip(start: clip.start, end: source), StudioClip(start: source, end: clip.end)])
        return result
    }

    /// Cuts a clip out. The last one can't go.
    func deleting(_ index: Int) -> [StudioClip]? {
        guard clips.count > 1, clips.indices.contains(index) else { return nil }
        var result = clips
        result.remove(at: index)
        return result
    }

    /// Moves a clip's start, kept after the clip before it and at least `minimum` before its own end.
    func settingStart(_ index: Int, to value: Double, minimum: Double) -> [StudioClip]? {
        guard clips.indices.contains(index) else { return nil }
        var result = clips
        let floor = index > 0 ? clips[index - 1].end : 0
        result[index].start = min(max(floor, value), clips[index].end - minimum)
        return result
    }

    /// Moves a clip's end, kept before the clip after it, inside the recording and at least `minimum` past its start.
    func settingEnd(_ index: Int, to value: Double, minimum: Double, sourceDuration: Double) -> [StudioClip]? {
        guard clips.indices.contains(index) else { return nil }
        var result = clips
        let ceiling = index < clips.count - 1 ? clips[index + 1].start : sourceDuration
        result[index].end = max(min(ceiling, value), clips[index].start + minimum)
        return result
    }
}

extension StudioEventLog {
    /// How long a shortcut stays on screen, and how long it takes to fade in and out, in seconds.
    static let keyDuration = 1.6
    static let keyFadeIn = 0.08
    static let keyFadeOut = 0.25

    /// The shortcut showing at `time` and how visible it is. A newer shortcut takes over at once.
    func keystroke(at time: Double) -> (label: String, opacity: Double)? {
        guard let key = keys.last(where: { $0.t <= time }) else { return nil }
        let elapsed = time - key.t
        guard elapsed < Self.keyDuration else { return nil }
        let opacity = min(1, elapsed / Self.keyFadeIn, (Self.keyDuration - elapsed) / Self.keyFadeOut)
        return (key.label, max(0, opacity))
    }
}
