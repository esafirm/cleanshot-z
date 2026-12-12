import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// The camera file of a Studio project.
struct StudioCameraSource: @unchecked Sendable {
    /// Held so the track stays usable. A track whose asset is gone can't be inserted into a composition.
    let asset: AVAsset
    let track: AVAssetTrack
    let duration: Double
    /// Pixel size, upright.
    let size: CGSize
    /// Time in `screen.mp4` where the camera file starts.
    let offset: Double

    static func load(_ url: URL, offset: Double) async -> StudioCameraSource? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform),
              let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else { return nil }
        let upright = CGRect(origin: .zero, size: size).applying(transform)
        return StudioCameraSource(asset: asset, track: track, duration: duration, size: CGSize(width: abs(upright.width), height: abs(upright.height)),
                                  offset: offset)
    }

    /// The part of the camera file that plays alongside `clip` of the screen, and where it starts in the clip.
    func range(for clip: StudioClip) -> (CMTimeRange, startInClip: Double)? {
        let from = max(0, clip.start - offset), to = min(duration, clip.end - offset)
        guard to - from > 0.01 else { return nil }
        let range = CMTimeRange(start: StudioComposition.time(from), end: StudioComposition.time(to))
        return (range, from - (clip.start - offset))
    }
}

/// Draws the overlays that sit on top of the zoomed video: the shortcut label and the camera.
struct StudioOverlays {
    private let keys: StudioKeystrokeStyle
    private let keySprites: [String: CIImage]
    private let keyMargin: CGFloat
    private let canvas: CGSize
    private let camera: StudioCameraStyle
    private let cameraRect: CGRect?
    private let cameraMask: CIImage?
    private let cameraFrame: CIImage?

    init(project: StudioProject, events: StudioEventLog, canvas: CGSize, cameraSize: CGSize?) {
        self.canvas = canvas
        keys = project.keystrokes
        camera = project.camera
        let short = min(canvas.width, canvas.height)
        keyMargin = short * 0.06
        var sprites: [String: CIImage] = [:]
        if keys.visible {
            for label in Set(events.keys.map(\.label)) {
                sprites[label] = Self.keySprite(label, style: keys, short: short)
            }
        }
        keySprites = sprites
        if camera.visible, let cameraSize, cameraSize.width > 0, cameraSize.height > 0 {
            let rect = Self.cameraRect(camera, canvas: canvas, source: cameraSize)
            let radius = Self.cameraRadius(camera.shape, rect: rect)
            let generator = CIFilter.roundedRectangleGenerator()
            generator.extent = rect
            generator.radius = Float(radius)
            generator.color = .white
            cameraRect = rect
            cameraMask = generator.outputImage
            cameraFrame = Self.cameraFrame(rect: rect, radius: radius).map { CIImage(cgImage: $0.image).transformed(
                by: CGAffineTransform(translationX: $0.origin.x, y: $0.origin.y)) }
        } else {
            cameraRect = nil
            cameraMask = nil
            cameraFrame = nil
        }
    }

    /// `image` with the overlays for `source` time drawn on top.
    func draw(over image: CIImage, source: Double, events: StudioEventLog, camera frame: CIImage?) -> CIImage {
        var result = image
        if let (label, opacity) = events.keystroke(at: source), let sprite = keySprites[label] {
            let size = sprite.extent.size
            let x = ((canvas.width - size.width) / 2).rounded()
            let y = keys.position == .bottom ? keyMargin : canvas.height - keyMargin - size.height
            var placed = sprite.transformed(by: CGAffineTransform(translationX: x, y: y))
            if opacity < 0.999 { placed = StudioRenderState.faded(placed, opacity) }
            result = placed.composited(over: result)
        }
        if let frame, let rect = cameraRect, let mask = cameraMask {
            if let cameraFrame { result = cameraFrame.composited(over: result) }
            result = Self.fit(frame, in: rect, mirrored: camera.mirrored).applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: result,
                kCIInputMaskImageKey: mask,
            ])
        }
        return result
    }

    // MARK: Camera

    static func cameraRect(_ style: StudioCameraStyle, canvas: CGSize, source: CGSize) -> CGRect {
        let short = min(canvas.width, canvas.height)
        let height = (short * style.size.share).rounded()
        let width = style.shape == .rectangle ? (height * min(max(source.width / source.height, 1), 16.0 / 9)).rounded() : height
        let margin = (short * 0.04).rounded()
        let left = style.corner == .bottomLeft || style.corner == .topLeft
        let bottom = style.corner == .bottomLeft || style.corner == .bottomRight
        return CGRect(x: left ? margin : canvas.width - margin - width, y: bottom ? margin : canvas.height - margin - height,
                      width: width, height: height)
    }

    static func cameraRadius(_ shape: StudioCameraStyle.Shape, rect: CGRect) -> CGFloat {
        switch shape {
        case .circle: min(rect.width, rect.height) / 2
        case .roundedSquare: rect.height * 0.22
        case .rectangle: rect.height * 0.1
        }
    }

    /// The camera picture cropped to fill `rect`, centered, and flipped when `mirrored`.
    static func fit(_ frame: CIImage, in rect: CGRect, mirrored: Bool) -> CIImage {
        let extent = frame.extent
        let aspect = rect.width / rect.height
        var crop = extent
        if extent.width / extent.height > aspect {
            crop.size.width = extent.height * aspect
            crop.origin.x = extent.midX - crop.width / 2
        } else {
            crop.size.height = extent.width / aspect
            crop.origin.y = extent.midY - crop.height / 2
        }
        let scale = rect.height / crop.height
        return frame.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.midX, y: -crop.midY)
            .concatenating(CGAffineTransform(scaleX: mirrored ? -scale : scale, y: scale))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
    }

    /// A soft shadow and a thin white border around the camera, like the bubble shown while recording.
    private static func cameraFrame(rect: CGRect, radius: CGFloat) -> (image: CGImage, origin: CGPoint)? {
        let pad = (rect.height * 0.14).rounded()
        let border = max(2, (rect.height * 0.02).rounded())
        let size = CGSize(width: rect.width + pad * 2, height: rect.height + pad * 2)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let shape = CGRect(x: pad, y: pad, width: rect.width, height: rect.height).insetBy(dx: -border, dy: -border)
        let path = CGPath(roundedRect: shape, cornerWidth: radius + border, cornerHeight: radius + border, transform: nil)
        context.setShadow(offset: CGSize(width: 0, height: -rect.height * 0.02), blur: rect.height * 0.08,
                          color: CGColor(gray: 0, alpha: 0.4))
        context.addPath(path)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillPath()
        return context.makeImage().map { ($0, CGPoint(x: rect.minX - pad, y: rect.minY - pad)) }
    }

    // MARK: Keystrokes

    /// A shortcut on a rounded label, sized for a video whose shorter side is `short` pixels.
    static func keySprite(_ label: String, style: StudioKeystrokeStyle, short: CGFloat) -> CIImage? {
        let fontSize = max(12, short * 0.04 * style.size.factor)
        let base = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? base
        let color = style.dark ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0.08, alpha: 1)
        let text = NSAttributedString(string: label, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        let line = CTLineCreateWithAttributedString(text)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let padX = (fontSize * 0.75).rounded(), padY = (fontSize * 0.42).rounded()
        let size = CGSize(width: (textWidth + padX * 2).rounded(.up), height: (ascent + descent + padY * 2).rounded(.up))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let radius = size.height * 0.3
        context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius, transform: nil))
        // Core Image blends in linear light, which makes see-through black look lighter than in the live overlay.
        context.setFillColor(style.dark ? CGColor(gray: 0, alpha: 0.82) : CGColor(gray: 1, alpha: 0.94))
        context.fillPath()
        context.textPosition = CGPoint(x: padX, y: padY + descent)
        CTLineDraw(line, context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
