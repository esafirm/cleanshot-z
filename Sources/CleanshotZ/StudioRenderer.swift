import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// A cursor image from the event log, ready to draw.
struct StudioCursorSprite {
    var image: CIImage
    /// Size in points.
    var size: CGSize
    /// Hotspot in points from the top left.
    var hotspot: CGPoint

    /// The system arrow, for recordings whose log has no cursor image. Drawn into a bitmap at 4× because a
    /// cursor image may have no bitmap of its own to hand out.
    @MainActor
    static var arrow: StudioCursorSprite? {
        let cursor = NSCursor.arrow
        let size = cursor.image.size
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4), pixelsHigh: Int(size.height * 4),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        cursor.image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage.map { StudioCursorSprite(image: CIImage(cgImage: $0), size: size, hotspot: cursor.hotSpot) }
    }
}

/// What a Studio project renders from: the raw recording, its event log and cursor images. Loaded once per
/// project, while every edit makes a new `StudioRenderState` from it.
final class StudioAssets: @unchecked Sendable {
    let project: URL
    let asset: AVURLAsset
    let videoTrack: AVAssetTrack
    let audioTracks: [AVAssetTrack]
    /// Pixel size of `screen.mp4`.
    let videoSize: CGSize
    let duration: Double
    let frameRate: Double
    let events: StudioEventLog
    let cursors: [String: StudioCursorSprite]
    /// Drawn when the log has no cursor image.
    let arrow: StudioCursorSprite?
    let wallpaper: CGImage?
    /// The camera from `camera.mov`, when it was on.
    let camera: StudioCameraSource?

    private init(project: URL, asset: AVURLAsset, videoTrack: AVAssetTrack, audioTracks: [AVAssetTrack], videoSize: CGSize,
                 duration: Double, frameRate: Double, events: StudioEventLog, cursors: [String: StudioCursorSprite],
                 arrow: StudioCursorSprite?, wallpaper: CGImage?, camera: StudioCameraSource?) {
        self.camera = camera
        self.project = project
        self.asset = asset
        self.videoTrack = videoTrack
        self.audioTracks = audioTracks
        self.videoSize = videoSize
        self.duration = duration
        self.frameRate = frameRate
        self.events = events
        self.cursors = cursors
        self.arrow = arrow
        self.wallpaper = wallpaper
    }

    @MainActor
    static func load(_ project: URL) async throws -> StudioAssets {
        let asset = AVURLAsset(url: StudioLibrary.screen(project))
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw Compressor.Failure.noVideo }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let (size, rate) = try await video.load(.naturalSize, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        // Without a log, the recording plays without a cursor, one point to a pixel.
        let events = (try? StudioLibrary.load(StudioEventLog.self, from: StudioLibrary.events(project)))
            ?? StudioEventLog(width: size.width, height: size.height, scale: 1)
        var cursors: [String: StudioCursorSprite] = [:]
        for (id, info) in events.cursorImages {
            let url = StudioLibrary.cursors(project).appendingPathComponent("\(id).png")
            guard let image = CIImage(contentsOf: url) else { continue }
            cursors[id] = StudioCursorSprite(image: image, size: CGSize(width: info.width, height: info.height),
                                             hotspot: CGPoint(x: info.hotspotX, y: info.hotspotY))
        }
        let arrow = StudioCursorSprite.arrow
        let wallpaper = NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
            .flatMap { NSImage(contentsOf: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let camera = await StudioCameraSource.load(StudioLibrary.camera(project), offset: events.cameraOffset ?? 0)
        return StudioAssets(project: project, asset: asset, videoTrack: video, audioTracks: audio, videoSize: size,
                            duration: duration.isFinite ? duration : 0, frameRate: Double(rate > 0 ? rate : 60),
                            events: events, cursors: cursors, arrow: arrow, wallpaper: wallpaper, camera: camera)
    }

    /// Assets for tests and other callers that already have everything in memory.
    static func make(project: URL, asset: AVURLAsset, videoTrack: AVAssetTrack, audioTracks: [AVAssetTrack], videoSize: CGSize,
                     duration: Double, frameRate: Double, events: StudioEventLog, cursors: [String: StudioCursorSprite] = [:],
                     arrow: StudioCursorSprite? = nil, wallpaper: CGImage? = nil, camera: StudioCameraSource? = nil) -> StudioAssets {
        StudioAssets(project: project, asset: asset, videoTrack: videoTrack, audioTracks: audioTracks, videoSize: videoSize,
                     duration: duration, frameRate: frameRate, events: events, cursors: cursors, arrow: arrow, wallpaper: wallpaper,
                     camera: camera)
    }
}

/// Everything needed to draw any frame of a project with one set of edits. Immutable, so the compositor can
/// use it from any thread.
final class StudioRenderState: @unchecked Sendable {
    let timeline: StudioTimeline
    let layout: StudioLayout
    let video: CGSize
    /// Pixels of the recording per point of the event log.
    let pointScale: CGFloat
    let events: StudioEventLog
    let cursor: StudioCursorStyle
    let cursorPath: StudioCursorPath
    let viewport: StudioCamera
    let overlays: StudioOverlays
    /// 0 turns motion blur off. 1 keeps the shutter open for the longest time, `shutter`.
    let motionBlur: Double
    /// The recording's length, in seconds.
    let sourceDuration: Double
    private let sprites: [String: StudioCursorSprite]
    private let arrow: StudioCursorSprite?
    private let backdrop: CIImage
    private let mask: CIImage?
    private let clickSprite: CIImage?

    /// The diameter of a click effect at size 1, in points.
    static let clickDiameter = 44.0
    private static let spritePixels = 256.0
    /// How long the shutter stays open at full motion blur, in seconds.
    static let shutter = 1.0 / 30
    /// The most moments averaged into one frame.
    static let maxBlurSamples = 12
    /// How far something may move, in canvas pixels, between two averaged moments.
    static let blurStep = 4.0

    init(project: StudioProject, video: CGSize, duration: Double, events: StudioEventLog,
         cursors: [String: StudioCursorSprite], arrow: StudioCursorSprite?, wallpaper: CGImage?, box: (Double, Double),
         cameraSize: CGSize? = nil) {
        timeline = StudioTimeline(clips: project.clips, sourceDuration: duration)
        sourceDuration = duration
        motionBlur = min(max(project.motionBlur, 0), 1)
        layout = StudioLayout(video: video, background: project.background, box: box)
        self.video = video
        pointScale = events.width > 0 ? video.width / events.width : 1
        self.events = events
        cursor = project.cursor
        let path = StudioCursorPath(events: events, style: project.cursor)
        cursorPath = path
        let layout = layout, unit = pointScale * layout.screen.width / video.width
        viewport = StudioCamera(zooms: project.zooms, timeline: timeline, canvas: layout.renderSize) { zoom, source in
            path.position(at: zoom.follows ? source : zoom.start)
                .map { Self.canvasPoint(layout: layout, unit: unit, x: $0.x, y: $0.y) }
        }
        overlays = StudioOverlays(project: project, events: events, canvas: layout.renderSize, cameraSize: cameraSize)
        sprites = cursors
        self.arrow = arrow
        let canvas = CGRect(origin: .zero, size: layout.renderSize)
        if project.background.visible {
            backdrop = Self.backdrop(project.background, layout: layout, wallpaper: wallpaper)
                .map { CIImage(cgImage: $0) } ?? CIImage(color: .black).cropped(to: canvas)
            let generator = CIFilter.roundedRectangleGenerator()
            generator.extent = layout.screen
            generator.radius = Float(layout.cornerRadius)
            generator.color = .white
            mask = generator.outputImage
        } else {
            backdrop = CIImage(color: .black).cropped(to: canvas)
            mask = nil
        }
        clickSprite = Self.clickSprite(style: project.cursor.clickStyle, color: project.cursor.clickColor)
    }

    convenience init(project: StudioProject, assets: StudioAssets, box: (Double, Double)) {
        self.init(project: project, video: assets.videoSize, duration: assets.duration, events: assets.events,
                  cursors: assets.cursors, arrow: assets.arrow, wallpaper: assets.wallpaper, box: box,
                  cameraSize: assets.camera?.size)
    }

    /// The finished frame at `outputTime`, given the recording's frame and the camera's frame for that time.
    func render(screen frame: CIImage, camera: CIImage? = nil, outputTime: Double) -> CIImage {
        let source = timeline.sourceTime(output: outputTime)
        let samples = blurSamples(outputTime: outputTime, source: source)
        var image: CIImage
        if samples > 1 {
            // Motion blur: the same recording frame seen at moments spread over the open shutter, averaged.
            // Frames that don't move draw once.
            let open = Self.shutter * motionBlur, weight = 1 / Double(samples)
            image = .empty()
            for index in 0..<samples {
                let offset = open * (Double(index) / Double(samples - 1) - 0.5)
                let moment = min(max(source + offset, 0), sourceDuration)
                let sample = Self.faded(compose(frame, outputTime: max(outputTime + offset, 0), source: moment), weight)
                image = index == 0 ? sample
                    : sample.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
            }
            image = image.cropped(to: CGRect(origin: .zero, size: layout.renderSize))
        } else {
            image = compose(frame, outputTime: outputTime, source: source)
        }
        return overlays.draw(over: image, source: source, events: events, camera: camera)
    }

    /// How many moments to average for the frame at `outputTime`: 1 when nothing moves enough to blur.
    /// Counts how far the zoomed screen's corners and the cursor travel while the shutter is open.
    func blurSamples(outputTime: Double, source: Double) -> Int {
        guard motionBlur > 0.001 else { return 1 }
        let half = Self.shutter * motionBlur / 2
        let before = viewport.transform(at: max(outputTime - half, 0)), after = viewport.transform(at: outputTime + half)
        let screen = layout.screen
        var travel = 0.0
        for corner in [CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX, y: screen.minY),
                       CGPoint(x: screen.minX, y: screen.maxY), CGPoint(x: screen.maxX, y: screen.maxY)] {
            travel = max(travel, Self.distance(corner.applying(before), corner.applying(after)))
        }
        if cursor.visible, let from = cursorPath.position(at: max(source - half, 0)),
           let to = cursorPath.position(at: min(source + half, sourceDuration)) {
            let unit = pointScale * layout.screen.width / video.width
            travel = max(travel, Self.distance(point(x: from.x, y: from.y, unit: unit).applying(before),
                                               point(x: to.x, y: to.y, unit: unit).applying(after)))
        }
        guard travel >= Self.blurStep else { return 1 }
        // One moment more than the gaps between them, so the first and last ends of the shutter both count.
        return min(Self.maxBlurSamples, Int((travel / Self.blurStep).rounded(.up)) + 1)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// One frame: the screen and cursor seen through the zoom at `outputTime`, over the backdrop.
    /// `source` is the recording time for the cursor and clicks.
    private func compose(_ frame: CIImage, outputTime: Double, source: Double) -> CIImage {
        let (level, _) = viewport.view(at: outputTime)
        let zoomed = level > 1.0001
        let zoom = zoomed ? viewport.transform(at: outputTime) : .identity
        let canvas = CGRect(origin: .zero, size: layout.renderSize)
        let screenRect = layout.screen.applying(zoom)
        let scale = layout.screen.width / video.width
        let origin = frame.extent.origin
        // One transform from recording pixels to the zoomed frame, so the screen is sampled once and stays sharp.
        var layer = frame.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: layout.screen.minX, y: layout.screen.minY))
            .concatenating(zoom))
        if cursor.visible {
            // Render pixels per point of the event log.
            let unit = pointScale * scale
            if let clickSprite {
                for (click, progress) in events.activeClicks(at: source) {
                    let center = point(x: click.x, y: click.y, unit: unit).applying(zoom)
                    layer = clickImage(clickSprite, at: center, progress: progress, unit: unit * level).composited(over: layer)
                }
            }
            let opacity = cursorPath.opacity(at: source)
            if opacity > 0.001, let position = cursorPath.position(at: source),
               let sprite = events.cursorShape(at: source).flatMap({ sprites[$0] }) ?? arrow {
                let tip = point(x: position.x, y: position.y, unit: unit).applying(zoom)
                var image = cursorImage(sprite, at: tip, unit: unit * level * cursor.size)
                if opacity < 0.999 { image = Self.faded(image, opacity) }
                layer = image.composited(over: layer)
            }
        }
        layer = layer.cropped(to: screenRect)
        let back = zoomed ? backdrop.transformed(by: zoom).cropped(to: canvas) : backdrop
        guard var mask else { return layer.composited(over: back).cropped(to: canvas) }
        if zoomed {
            let generator = CIFilter.roundedRectangleGenerator()
            generator.extent = screenRect
            generator.radius = Float(layout.cornerRadius * level)
            generator.color = .white
            mask = generator.outputImage ?? mask
        }
        return layer.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: back,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: canvas)
    }

    /// A point in event log points, from the recording's top left, on the canvas.
    private func point(x: Double, y: Double, unit: CGFloat) -> CGPoint {
        Self.canvasPoint(layout: layout, unit: unit, x: x, y: y)
    }

    static func canvasPoint(layout: StudioLayout, unit: CGFloat, x: Double, y: Double) -> CGPoint {
        CGPoint(x: layout.screen.minX + x * unit, y: layout.screen.maxY - y * unit)
    }

    private func cursorImage(_ sprite: StudioCursorSprite, at tip: CGPoint, unit: CGFloat) -> CIImage {
        let extent = sprite.image.extent
        guard extent.width > 0, sprite.size.width > 0 else { return .empty() }
        let scale = sprite.size.width * unit / extent.width
        let x = tip.x - sprite.hotspot.x * unit
        let y = tip.y - (sprite.size.height - sprite.hotspot.y) * unit
        return sprite.image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: x, y: y)))
    }

    static func faded(_ image: CIImage, _ alpha: Double) -> CIImage {
        // Color matrices work on unpremultiplied color, so scaling alpha alone fades the image.
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha),
        ])
    }

    private func clickImage(_ sprite: CIImage, at center: CGPoint, progress: Double, unit: CGFloat) -> CIImage {
        // Grows quickly, then fades while it settles.
        let eased = 1 - pow(1 - progress, 3)
        let radius = Self.clickDiameter / 2 * cursor.clickSize * unit * (0.4 + 0.6 * eased)
        let scale = radius * 2 / Self.spritePixels
        let alpha = 1 - progress
        return Self.faded(sprite, alpha)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(translationX: center.x - radius, y: center.y - radius)))
    }

    private static func clickSprite(style: StudioCursorStyle.ClickStyle, color: StudioColor) -> CIImage? {
        guard style != .none else { return nil }
        let pixels = Int(spritePixels)
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        switch style {
        case .ring:
            let line = spritePixels * 0.09
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(line)
            context.strokeEllipse(in: rect.insetBy(dx: line / 2, dy: line / 2))
        case .filled:
            context.setFillColor(color.cgColor.copy(alpha: color.alpha * 0.45) ?? color.cgColor)
            context.fillEllipse(in: rect)
        case .none:
            break
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// The fill and the screen's shadow, drawn once per set of edits.
    private static func backdrop(_ background: StudioBackground, layout: StudioLayout, wallpaper: CGImage?) -> CGImage? {
        let size = layout.renderSize
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        switch background.fill {
        case let .gradient(index):
            let pair = BackgroundStyle.gradients[index % BackgroundStyle.gradients.count]
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                         colors: [pair.0.cgColor, pair.1.cgColor] as CFArray, locations: [0, 1]) {
                // Top left to bottom right, as in Annotate.
                context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        case let .solid(index):
            context.setFillColor(BackgroundStyle.solids[index % BackgroundStyle.solids.count].cgColor)
            context.fill(rect)
        case .wallpaper:
            if let wallpaper {
                let scale = max(rect.width / CGFloat(wallpaper.width), rect.height / CGFloat(wallpaper.height))
                let fitted = CGSize(width: CGFloat(wallpaper.width) * scale, height: CGFloat(wallpaper.height) * scale)
                context.interpolationQuality = .high
                context.draw(wallpaper, in: CGRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2,
                                                   width: fitted.width, height: fitted.height))
            } else {
                context.setFillColor(NSColor.darkGray.cgColor)
                context.fill(rect)
            }
        }
        if background.shadow {
            let short = min(layout.screen.width, layout.screen.height)
            context.setShadow(offset: CGSize(width: 0, height: -short * 0.015), blur: short * 0.05,
                              color: CGColor(gray: 0, alpha: 0.45))
            context.addPath(CGPath(roundedRect: layout.screen, cornerWidth: layout.cornerRadius,
                                   cornerHeight: layout.cornerRadius, transform: nil))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
        }
        return context.makeImage()
    }
}

/// Runs every frame of a Studio composition through its `StudioRenderState`, for playback and export alike.
final class StudioCompositor: NSObject, AVVideoCompositing {
    static let context = CIContext(options: [.cacheIntermediates: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static let pixelFormat: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.pixelFormat }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.pixelFormat }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? StudioInstruction,
              let frame = request.sourceFrame(byTrackID: instruction.tracks.screen),
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "Studio", code: 1, userInfo: [NSLocalizedDescriptionKey: "A frame couldn’t be drawn."]))
            return
        }
        let state = instruction.state
        // The camera has gaps where it started late or ended early. Those frames go without it.
        let camera = instruction.tracks.camera.flatMap { request.sourceFrame(byTrackID: $0) }.map { CIImage(cvPixelBuffer: $0) }
        let image = state.render(screen: CIImage(cvPixelBuffer: frame), camera: camera, outputTime: request.compositionTime.seconds)
        Self.context.render(image, to: output, bounds: CGRect(origin: .zero, size: state.layout.renderSize), colorSpace: Self.colorSpace)
        request.finish(withComposedVideoFrame: output)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

/// The video tracks of a Studio composition.
struct StudioTracks: Equatable {
    var screen: CMPersistentTrackID
    var camera: CMPersistentTrackID?

    static let none = StudioTracks(screen: kCMPersistentTrackID_Invalid)
}

/// Carries the render state to the compositor.
final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let tracks: StudioTracks
    let state: StudioRenderState

    init(timeRange: CMTimeRange, tracks: StudioTracks, state: StudioRenderState) {
        self.timeRange = timeRange
        self.tracks = tracks
        self.state = state
        requiredSourceTrackIDs = ([tracks.screen] + [tracks.camera].compactMap { $0 }).map { NSNumber(value: $0) }
    }
}

/// Builds the edited video out of the raw recording.
enum StudioComposition {
    static let timescale: CMTimeScale = 60_000

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: timescale) }

    /// The kept clips one after another, with the screen, every audio track and the camera in step.
    static func make(_ assets: StudioAssets, timeline: StudioTimeline) throws -> (AVMutableComposition, StudioTracks) {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Compressor.Failure.noVideo
        }
        let audio = assets.audioTracks.compactMap { track in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid).map { ($0, track) }
        }
        let camera = assets.camera.flatMap { source in
            composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid).map { ($0, source) }
        }
        var cursor = CMTime.zero
        var cameraUsed = false
        for clip in timeline.clips {
            let range = CMTimeRange(start: time(clip.start), end: time(clip.end))
            try video.insertTimeRange(range, of: assets.videoTrack, at: cursor)
            for (target, source) in audio {
                try? target.insertTimeRange(range, of: source, at: cursor)
            }
            if let (target, source) = camera, let (part, startInClip) = source.range(for: clip) {
                if (try? target.insertTimeRange(part, of: source.track, at: cursor + time(startInClip))) != nil { cameraUsed = true }
            }
            cursor = cursor + range.duration
        }
        if let (target, _) = camera, !cameraUsed { composition.removeTrack(target) }
        return (composition, StudioTracks(screen: video.trackID, camera: cameraUsed ? camera?.0.trackID : nil))
    }

    static func videoComposition(_ tracks: StudioTracks, duration: CMTime, state: StudioRenderState,
                                 fps: Double) -> AVMutableVideoComposition {
        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = StudioCompositor.self
        composition.renderSize = state.layout.renderSize
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded())))
        composition.instructions = [StudioInstruction(timeRange: CMTimeRange(start: .zero, duration: duration),
                                                      tracks: tracks, state: state)]
        return composition
    }
}
