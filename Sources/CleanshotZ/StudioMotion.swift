import CoreGraphics
import Foundation

/// The cursor as Studio draws it: the logged path, smoothed by a critically damped spring and pinned back to
/// the real position around clicks, with an opacity for hiding it when idle. Sampled at a fixed rate in source
/// time, so lookups while rendering are cheap.
struct StudioCursorPath: Equatable {
    /// Samples per second.
    static let rate = 120.0
    /// How long the cursor has to rest before it fades out, in seconds.
    static let idleDelay = 2.0
    static let fadeOut = 0.3
    static let fadeIn = 0.12
    /// Movement under this many points doesn't count as moving.
    static let restThreshold = 1.0
    /// Width of the pull back to the real position around a click, in seconds.
    static let clickPin = 0.1

    private(set) var start = 0.0
    private(set) var points: [CGPoint] = []
    private(set) var opacities: [Double] = []

    init(events: StudioEventLog, style: StudioCursorStyle) {
        guard let first = events.cursor.first, let last = events.cursor.last else { return }
        start = first.t
        let count = max(1, Int(((last.t - first.t) * Self.rate).rounded(.up)) + 1)
        let raw = (0..<count).map { events.cursorPosition(at: start + Double($0) / Self.rate) ?? .zero }
        points = style.smoothing > 0.001 ? Self.smooth(raw, stiffness: Self.stiffness(style.smoothing), start: start,
                                                       clicks: events.clicks.filter(\.down).map(\.t)) : raw
        opacities = style.hidesWhenIdle ? Self.idleOpacity(raw) : []
    }

    /// Spring speed for a smoothing amount from 0 to 1. More smoothing is a slower spring.
    static func stiffness(_ smoothing: Double) -> Double {
        36 * pow(0.14, min(max(smoothing, 0), 1))
    }

    var isEmpty: Bool { points.isEmpty }

    /// The drawn position at `time`, in event log points.
    func position(at time: Double) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        let index = (time - start) * Self.rate
        if index <= 0 { return points[0] }
        let low = Int(index)
        if low >= points.count - 1 { return points[points.count - 1] }
        let share = index - Double(low)
        let a = points[low], b = points[low + 1]
        return CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
    }

    /// 1 while the cursor shows, 0 once it has faded out for being idle.
    func opacity(at time: Double) -> Double {
        guard !opacities.isEmpty else { return 1 }
        let index = Int(((time - start) * Self.rate).rounded())
        return opacities[min(max(index, 0), opacities.count - 1)]
    }

    /// Follows `raw` with a critically damped spring of angular speed `stiffness`, then pulls each point back
    /// toward the real one near a click, so a click lands where it really happened.
    static func smooth(_ raw: [CGPoint], stiffness omega: Double, start: Double, clicks: [Double]) -> [CGPoint] {
        guard var position = raw.first else { return raw }
        var velocity = CGVector.zero
        let steps = 4
        let dt = 1 / rate / Double(steps)
        var result: [CGPoint] = []
        result.reserveCapacity(raw.count)
        for (index, target) in raw.enumerated() {
            if index > 0 {
                let from = raw[index - 1]
                for step in 1...steps {
                    // The target moves between samples too, so the spring never chases a staircase.
                    let share = Double(step) / Double(steps)
                    let goal = CGPoint(x: from.x + (target.x - from.x) * share, y: from.y + (target.y - from.y) * share)
                    let ax = omega * omega * (goal.x - position.x) - 2 * omega * velocity.dx
                    let ay = omega * omega * (goal.y - position.y) - 2 * omega * velocity.dy
                    velocity.dx += ax * dt
                    velocity.dy += ay * dt
                    position.x += velocity.dx * dt
                    position.y += velocity.dy * dt
                }
            }
            result.append(position)
        }
        guard !clicks.isEmpty else { return result }
        let sorted = clicks.sorted()
        var next = 0
        for index in result.indices {
            let time = start + Double(index) / rate
            while next < sorted.count - 1, sorted[next + 1] <= time { next += 1 }
            let near = [sorted[next], sorted[min(next + 1, sorted.count - 1)]].map { abs($0 - time) }.min() ?? .infinity
            guard near < clickPin * 4 else { continue }
            let pull = exp(-pow(near / clickPin, 2) / 2)
            let real = raw[index]
            result[index] = CGPoint(x: result[index].x + (real.x - result[index].x) * pull,
                                    y: result[index].y + (real.y - result[index].y) * pull)
        }
        return result
    }

    /// Fades out after `idleDelay` seconds at rest and back in on the first move.
    static func idleOpacity(_ raw: [CGPoint]) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(raw.count)
        var restingSince = 0
        var opacity = 1.0
        for index in raw.indices {
            if index > 0, hypot(raw[index].x - raw[restingSince].x, raw[index].y - raw[restingSince].y) > restThreshold {
                restingSince = index
            }
            let rested = Double(index - restingSince) / rate
            if rested >= idleDelay {
                opacity = max(0, opacity - 1 / (fadeOut * rate))
            } else {
                opacity = min(1, opacity + 1 / (fadeIn * rate))
            }
            result.append(opacity)
        }
        return result
    }
}

extension StudioZoom {
    /// Clicks closer than this in time and space zoom together.
    static let clusterGap = 2.5
    static let clusterDistance = 300.0
    /// A zoom starts this long before the first click and ends this long after the last.
    static let leadIn = 0.5
    static let tail = 1.5
    /// Typing counts as a burst at this many presses with gaps of at most `typingGap`.
    static let typingPresses = 5
    static let typingGap = 1.0

    /// Smart Zooms for a recording: one per cluster of clicks and per burst of typing, merged where they
    /// overlap, at least `minimumLength` long and inside the recording.
    static func auto(from events: StudioEventLog, duration: Double, scale: Double = defaultScale) -> [StudioZoom] {
        var spans: [(Double, Double)] = []
        let presses = events.clicks.filter(\.down).sorted { $0.t < $1.t }
        var cluster: [StudioEventLog.Click] = []
        func closeCluster() {
            guard let first = cluster.first, let last = cluster.last else { return }
            spans.append((first.t - leadIn, last.t + tail))
            cluster = []
        }
        for click in presses {
            if let previous = cluster.last,
               click.t - previous.t > clusterGap || hypot(click.x - previous.x, click.y - previous.y) > clusterDistance {
                closeCluster()
            }
            cluster.append(click)
        }
        closeCluster()

        var burst: [Double] = []
        func closeBurst() {
            if burst.count >= typingPresses, let first = burst.first, let last = burst.last {
                spans.append((first - leadIn, last + 1))
            }
            burst = []
        }
        for time in events.typing.sorted() {
            if let previous = burst.last, time - previous > typingGap { closeBurst() }
            burst.append(time)
        }
        closeBurst()

        var merged: [(Double, Double)] = []
        for span in spans.sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, span.0 <= last.1 + 0.3 {
                merged[merged.count - 1].1 = max(last.1, span.1)
            } else {
                merged.append(span)
            }
        }
        return merged.compactMap { span in
            var start = max(0, span.0), end = min(duration, span.1)
            if end - start < minimumLength {
                end = min(duration, start + minimumLength)
                start = max(0, end - minimumLength)
            }
            guard end - start >= minimumLength * 0.5 else { return nil }
            return StudioZoom(start: start, end: end, scale: scale, auto: true)
        }
    }
}

extension StudioProject {
    /// Adds the automatic zooms once, the first time the project is prepared for rendering.
    mutating func addAutoZooms(events: StudioEventLog, duration: Double, scale: Double = StudioZoom.defaultScale) {
        guard !autoZoomed else { return }
        autoZoomed = true
        zooms += StudioZoom.auto(from: events, duration: duration, scale: scale)
        zooms.sort { $0.start < $1.start }
    }
}

/// Where the virtual camera looks in each output frame: how far it's zoomed in and its center on the canvas.
/// Sampled at a fixed rate over the edited video, with a spring that keeps pans smooth.
struct StudioCamera: Equatable {
    static let rate = 60.0
    /// Seconds a zoom takes to ease in or out.
    static let ramp = 0.6
    /// Spring speed of the pan while zoomed.
    static let panStiffness = 7.0
    /// The cursor can move inside this share of the view before the camera follows.
    static let deadZone = 0.5

    private(set) var levels: [Double] = []
    private(set) var centers: [CGPoint] = []
    let canvas: CGSize

    /// Zoom 1 at the canvas center for every frame.
    init(canvas: CGSize) {
        self.canvas = canvas
    }

    /// `target` gives the canvas point to look at for a zoom at a source time.
    init(zooms: [StudioZoom], timeline: StudioTimeline, canvas: CGSize, target: (StudioZoom, Double) -> CGPoint?) {
        self.canvas = canvas
        let zooms = zooms.sorted { $0.start < $1.start }
        guard !zooms.isEmpty else { return }
        let middle = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        let count = max(1, Int((timeline.duration * Self.rate).rounded(.up)) + 1)
        levels.reserveCapacity(count)
        centers.reserveCapacity(count)
        var center = middle, velocity = CGVector.zero, goal = middle
        let dt = 1 / Self.rate
        for index in 0..<count {
            let source = timeline.sourceTime(output: Double(index) * dt)
            var level = 1.0
            var active: StudioZoom?
            for zoom in zooms where source >= zoom.start && source <= zoom.end {
                let ramp = min(Self.ramp, zoom.duration / 2)
                let edge = min(source - zoom.start, zoom.end - source) / max(ramp, 0.001)
                let value = 1 + (zoom.scale - 1) * Self.smoothstep(min(1, edge))
                if value > level { level = value; active = zoom }
            }
            let point = active.flatMap { target($0, source) }
            if level <= 1.001 || point == nil {
                // Out of a zoom the camera waits on the cursor, so the next zoom heads straight for it.
                let upcoming = zooms.first { $0.end >= source } ?? zooms[zooms.count - 1]
                let resting = point ?? target(upcoming, source) ?? middle
                center = resting
                goal = resting
                velocity = .zero
            } else if let point {
                let view = CGSize(width: canvas.width / level, height: canvas.height / level)
                if abs(point.x - center.x) > view.width * Self.deadZone / 2 || abs(point.y - center.y) > view.height * Self.deadZone / 2 {
                    goal = point
                }
                let omega = Self.panStiffness
                for _ in 0..<4 {
                    let step = dt / 4
                    velocity.dx += (omega * omega * (goal.x - center.x) - 2 * omega * velocity.dx) * step
                    velocity.dy += (omega * omega * (goal.y - center.y) - 2 * omega * velocity.dy) * step
                    center.x += velocity.dx * step
                    center.y += velocity.dy * step
                }
            }
            levels.append(level)
            centers.append(center)
        }
    }

    static func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The zoom and the center of the view at `output` seconds, with the view kept inside the canvas.
    func view(at output: Double) -> (level: Double, center: CGPoint) {
        let middle = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        guard !levels.isEmpty else { return (1, middle) }
        let index = max(0, output * Self.rate)
        let low = min(Int(index), levels.count - 1), high = min(low + 1, levels.count - 1)
        let share = index - Double(low)
        let level = levels[low] + (levels[high] - levels[low]) * share
        let a = centers[low], b = centers[high]
        var center = CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
        let half = CGSize(width: canvas.width / level / 2, height: canvas.height / level / 2)
        center.x = min(max(center.x, half.width), canvas.width - half.width)
        center.y = min(max(center.y, half.height), canvas.height - half.height)
        return (level, center)
    }

    /// Maps a point on the canvas to the zoomed frame.
    func transform(at output: Double) -> CGAffineTransform {
        let (level, center) = view(at: output)
        return CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(scaleX: level, y: level))
            .concatenating(CGAffineTransform(translationX: canvas.width / 2, y: canvas.height / 2))
    }
}
