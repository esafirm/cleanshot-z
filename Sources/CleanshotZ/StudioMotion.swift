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
