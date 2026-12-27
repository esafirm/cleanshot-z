import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A capture waiting in Quick Preview.
enum PreviewItem {
    case screenshot(CaptureResult)
    case recording(VideoPreview)

    var isStudio: Bool {
        if case let .recording(video) = self { video.project != nil } else { false }
    }

    /// Stable identity of a card in the Quick Preview stack.
    var id: String {
        switch self {
        case let .screenshot(result): result.id.uuidString
        case let .recording(video): video.url.path
        }
    }
}

extension CaptureResult {
    /// Puts the capture on the clipboard. A saved capture goes on as its file plus the image data,
    /// so it pastes into Finder, chats and image editors alike.
    func copyToPasteboard() throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let fileURL { pasteboard.writeObjects([fileURL as NSURL]) }
        guard pasteboard.setData(data, forType: pasteboardType) else { throw CaptureError.clipboard }
    }

    /// Writes the capture into `folder` and returns the file. An earlier save of the same capture is reused.
    /// A different file with the same name is kept, and the capture gets a numbered name instead.
    @discardableResult
    func save(in folder: URL) throws -> URL {
        let first = folder.appendingPathComponent(filename)
        let base = first.deletingPathExtension().lastPathComponent, ext = first.pathExtension
        var url = first, number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
            if size == data.count, (try? Data(contentsOf: url)) == data { return url }
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Saves over `previous`, an earlier version of the same image, so repeated saves keep one file.
    /// If that file was moved, changed by another app or has another format, this one gets its own.
    func save(in folder: URL, replacing previous: CaptureResult?) throws -> URL {
        guard let previous, previous.type == type, let url = previous.fileURL,
              (try? Data(contentsOf: url)) == previous.data else { return try save(in: folder) }
        try data.write(to: url, options: .atomic)
        return url
    }

    /// The capture's file, writing it to a temporary folder first when it isn't on disk yet.
    /// Other apps, Mail and Quick Look need a file.
    func temporaryFile() throws -> URL {
        if let fileURL { return fileURL }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Captures", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url) }
        return url
    }

    /// The capture turned a quarter turn counterclockwise, in the same format and with the same name.
    func rotatedLeft() throws -> CaptureResult {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.emptyImage }
        let width = pixels.width, height = pixels.height
        let space = pixels.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: height, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.emptyImage
        }
        context.translateBy(x: CGFloat(height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rotated = context.makeImage() else { throw CaptureError.emptyImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw CaptureError.emptyImage
        }
        let options = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary : nil
        CGImageDestinationAddImage(destination, rotated, options)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.emptyImage }
        return try CaptureResult(data: output as Data, type: type, filename: filename)
    }
}

/// Apps that can open a file type, the default app first.
enum OpenWith {
    static func apps(for type: UTType) -> [URL] {
        let all = NSWorkspace.shared.urlsForApplications(toOpen: type)
        guard let preferred = NSWorkspace.shared.urlForApplication(toOpen: type) else { return all }
        return [preferred] + all.filter { $0.standardizedFileURL != preferred.standardizedFileURL }
    }

    static func name(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = CGSize(width: 16, height: 16)
        return icon
    }
}
