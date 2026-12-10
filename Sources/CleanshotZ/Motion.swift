import AppKit
import SwiftUI

/// Shared timings so every panel appears and leaves the same way.
enum Motion {
    static let appear: TimeInterval = 0.16
    static let disappear: TimeInterval = 0.14
    static let slide: TimeInterval = 0.24
    static let resize: TimeInterval = 0.2

    static let press = Animation.easeOut(duration: 0.1)
    static let hover = Animation.easeOut(duration: 0.12)
    static let fade = Animation.easeOut(duration: 0.16)
    static let snap = Animation.snappy(duration: 0.24)
}

/// Bumped on every fade so a fade-out that finishes after the window was shown again leaves it alone.
@MainActor private var fadeTokens: [ObjectIdentifier: Int] = [:]

extension NSWindow {
    @MainActor private func nextFadeToken() -> Int {
        let token = (fadeTokens[ObjectIdentifier(self)] ?? 0) + 1
        fadeTokens[ObjectIdentifier(self)] = token
        return token
    }

    /// Stops a running fade so the window stays up at full alpha.
    @MainActor func cancelFade() {
        _ = nextFadeToken()
        alphaValue = 1
    }

    /// Orders the window in at zero alpha and fades it up, optionally sliding it from `start` to its frame.
    @MainActor func fadeIn(to alpha: CGFloat = 1, from start: CGRect? = nil, makeKey: Bool = false) {
        _ = nextFadeToken()
        let target = frame
        if let start { setFrame(start, display: false) }
        alphaValue = 0
        orderFrontRegardless()
        if makeKey { self.makeKey() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = start == nil ? Motion.appear : Motion.slide
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            if start != nil { animator().setFrame(target, display: true) }
            animator().alphaValue = alpha
        }
    }

    /// Moves or resizes the window on the shared timing.
    @MainActor func animateFrame(to target: CGRect) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.resize
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(target, display: true)
        }
    }

    /// Fades the window out, optionally sliding it to `end`, then orders it out and runs `completion`.
    @MainActor func fadeOut(to end: CGRect? = nil, completion: (() -> Void)? = nil) {
        guard isVisible else {
            completion?()
            return
        }
        let token = nextFadeToken()
        let restore = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = end == nil ? Motion.disappear : Motion.slide
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            if let end { animator().setFrame(end, display: true) }
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, fadeTokens[ObjectIdentifier(self)] == token else { return }
                self.orderOut(nil)
                self.alphaValue = 1
                if end != nil { self.setFrame(restore, display: false) }
                completion?()
            }
        }
    }
}
