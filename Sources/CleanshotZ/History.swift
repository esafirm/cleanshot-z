import Carbon
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Store

struct HistoryEntry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case screenshot, video, gif, studio }

    let id: UUID
    let date: Date
    let kind: Kind
    /// The capture's name when it was taken.
    let name: String
    /// The copy in the history folder.
    let file: String
    let width: Int
    let height: Int
    /// Path of a recording kept where it was saved instead of copied, because it is on another drive.
    var original: String?
    /// Path of a Studio project folder. The entry owns it, so removing the entry deletes the project.
    var project: String?

    var aspect: CGFloat { width > 0 && height > 0 ? CGFloat(width) / CGFloat(height) : 1.6 }
}

/// Every capture, copied into Application Support so it can be restored to Quick Preview later.
@MainActor
final class CaptureHistory: ObservableObject {
    /// Newest first.
    @Published private(set) var entries: [HistoryEntry] = []
    let folder: URL
    private var thumbnails: [UUID: NSImage] = [:]
    private var indexURL: URL { folder.appendingPathComponent("index.json") }

    nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cleanshot Z", isDirectory: true)
            .appendingPathComponent("History", isDirectory: true)
    }

    init(folder: URL = CaptureHistory.defaultFolder) {
        self.folder = folder
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            // A linked recording stays even when its drive is unplugged, so it comes back once the drive does.
            entries = saved.filter { $0.original != nil || FileManager.default.fileExists(atPath: url(for: $0).path) }
        }
    }

    func url(for entry: HistoryEntry) -> URL {
        if let project = entry.project { return StudioLibrary.screen(URL(fileURLWithPath: project)) }
        return entry.original.map { URL(fileURLWithPath: $0) } ?? folder.appendingPathComponent(entry.file)
    }
    private func thumbnailURL(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString)-thumb.png") }

    /// Copies a capture into the history folder, or links a recording that is on another drive.
    func add(_ item: PreviewItem) {
        let id = UUID()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch item {
        case let .screenshot(result):
            let ext = result.type.preferredFilenameExtension ?? "png"
            let entry = HistoryEntry(id: id, date: .now, kind: result.type == .gif ? .gif : .screenshot,
                                     name: result.filename, file: "\(id.uuidString).\(ext)",
                                     width: Int(result.size.width), height: Int(result.size.height))
            do {
                try result.data.write(to: url(for: entry))
            } catch {
                return
            }
            if let thumbnail = Self.thumbnail(of: result.data) { saveThumbnail(thumbnail, id: id) }
            insert(entry)
        case let .recording(video):
            let thumbnail = video.thumbnail.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            if let project = video.project {
                addStudio(project, thumbnail: thumbnail)
                return
            }
            addVideo(at: video.url, thumbnail: thumbnail, copy: Self.sameVolume(video.url, folder))
        }
    }

    /// Records a video. On the same drive the copy is an APFS clone and costs almost nothing, so it is copied
    /// off the main thread. On another drive it is linked instead, and restoring needs the original file.
    func addVideo(at source: URL, thumbnail: CGImage?, copy: Bool) {
        let id = UUID()
        let ext = source.pathExtension.isEmpty ? "mp4" : source.pathExtension
        let entry = HistoryEntry(id: id, date: .now, kind: .video, name: source.lastPathComponent,
                                 file: "\(id.uuidString).\(ext)", width: thumbnail?.width ?? 0,
                                 height: thumbnail?.height ?? 0, original: copy ? nil : source.path)
        if let thumbnail { saveThumbnail(thumbnail, id: id) }
        guard copy else {
            insert(entry)
            return
        }
        let destination = url(for: entry)
        Task.detached(priority: .utility) {
            guard (try? FileManager.default.copyItem(at: source, to: destination)) != nil else { return }
            await MainActor.run { self.insert(entry) }
        }
    }

    /// Records a Studio project. Its entry follows the Studio limit, not the capture history limit.
    func addStudio(_ project: URL, thumbnail: CGImage?) {
        let id = UUID()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (try? StudioLibrary.load(StudioProject.self, from: StudioLibrary.document(project)))?.name
        let entry = HistoryEntry(id: id, date: .now, kind: .studio, name: name ?? "Studio Recording", file: "",
                                 width: thumbnail?.width ?? 0, height: thumbnail?.height ?? 0, project: project.path)
        if let thumbnail { saveThumbnail(thumbnail, id: id) }
        insert(entry)
    }

    nonisolated static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let first = volume(a), let second = volume(b) else { return false }
        return first.isEqual(second)
    }

    private func insert(_ entry: HistoryEntry) {
        entries.insert(entry, at: 0)
        save()
    }

    func remove(_ entry: HistoryEntry) {
        // A linked recording is the user's own file, so only the history entry goes.
        if let project = entry.project {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: project))
        } else if entry.original == nil {
            try? FileManager.default.removeItem(at: url(for: entry))
        }
        try? FileManager.default.removeItem(at: thumbnailURL(for: entry.id))
        thumbnails[entry.id] = nil
        entries.removeAll { $0.id == entry.id }
        save()
    }

    /// Drops captures older than the given number of days. Zero keeps everything. Studio projects have their own limit.
    func prune(keepingDays days: Int, now: Date = .now) {
        guard days > 0 else { return }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        for entry in entries where entry.kind != .studio && entry.date < cutoff { remove(entry) }
    }

    /// Removes every capture. Studio projects stay.
    func clear() {
        for entry in entries where entry.kind != .studio { remove(entry) }
    }

    var studioEntries: [HistoryEntry] { entries.filter { $0.kind == .studio } }

    /// Drops Studio projects not edited in the given number of days, except the ones in `open`. Zero keeps
    /// everything. Project folders without an entry, left by a crash, go once they're as old.
    func pruneStudio(keepingDays days: Int, keeping open: Set<String> = [], library: URL = StudioLibrary.defaultFolder,
                     now: Date = .now) {
        guard days > 0 else { return }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        for entry in studioEntries {
            guard let project = entry.project, !open.contains(project) else { continue }
            let edited = StudioLibrary.lastEdited(URL(fileURLWithPath: project)).map { max($0, entry.date) } ?? entry.date
            if edited < cutoff { remove(entry) }
        }
        let known = Set(entries.compactMap(\.project)).union(open)
        let folders = (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.pathExtension == StudioLibrary.pathExtension && !known.contains(folder.path) {
            if let edited = StudioLibrary.lastEdited(folder), edited < cutoff {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// Removes every Studio project except the ones in `open`.
    func clearStudio(keeping open: Set<String> = []) {
        for entry in studioEntries where !open.contains(entry.project ?? "") { remove(entry) }
    }

    func thumbnail(for entry: HistoryEntry) -> NSImage? {
        if let cached = thumbnails[entry.id] { return cached }
        let image = NSImage(contentsOf: thumbnailURL(for: entry.id))
        thumbnails[entry.id] = image
        return image
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func saveThumbnail(_ image: CGImage, id: UUID) {
        guard let destination = CGImageDestinationCreateWithURL(thumbnailURL(for: id) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    private static func thumbnail(of data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 800,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }
}

// MARK: - Overlay

@MainActor
final class HistoryModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", screenshots = "Screenshots", videos = "Videos", gifs = "GIFs"
        var id: Self { self }

        func matches(_ entry: HistoryEntry) -> Bool {
            switch self {
            case .all: true
            case .screenshots: entry.kind == .screenshot
            case .videos: entry.kind == .video || entry.kind == .studio
            case .gifs: entry.kind == .gif
            }
        }
    }

    let history: CaptureHistory
    @Published var filter: Filter = .all { didSet { selection = visible.first?.id } }
    @Published var selection: UUID?
    var onRestore: ((HistoryEntry) -> Void)?
    var onClose: (() -> Void)?

    init(history: CaptureHistory) {
        self.history = history
        selection = history.entries.first?.id
    }

    var visible: [HistoryEntry] { history.entries.filter(filter.matches) }

    var selected: HistoryEntry? { visible.first { $0.id == selection } }

    func move(by step: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection } ?? 0
        selection = list[min(max(index + step, 0), list.count - 1)].id
    }

    func cycleFilter() {
        let all = Filter.allCases
        filter = all[(all.firstIndex(of: filter)! + 1) % all.count]
    }

    func restore() {
        if let selected { onRestore?(selected) }
    }

    func deleteSelected() {
        guard let selected else { return }
        let index = visible.firstIndex(of: selected) ?? 0
        history.remove(selected)
        let remaining = visible
        selection = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        objectWillChange.send()
    }
}

/// CleanShot's capture history: a dark band across the screen with filter chips and a carousel.
struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    @ObservedObject var history: CaptureHistory
    @State private var appeared = false
    private static let bandHeight: CGFloat = 420

    init(model: HistoryModel) {
        self.model = model
        history = model.history
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { model.onClose?() }
            band
                .offset(y: appeared ? 0 : 30)
                .opacity(appeared ? 1 : 0)
        }
        .environment(\.colorScheme, .dark)
        .onAppear { withAnimation(Motion.snap) { appeared = true } }
    }

    private var band: some View {
        VStack(spacing: 28) {
            HStack(spacing: 14) {
                ForEach(HistoryModel.Filter.allCases) { filter in
                    Button {
                        withAnimation(Motion.snap) { model.filter = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 32)
                            .background(Capsule().fill(model.filter == filter ? Color.accentColor : .white.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            carousel
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .frame(height: Self.bandHeight)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.62)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.18)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.18)).frame(height: 1) }
        .shadow(color: .black.opacity(0.35), radius: 30)
    }

    @ViewBuilder
    private var carousel: some View {
        let list = model.visible
        if list.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 34, weight: .light))
                Text(history.entries.isEmpty ? "No captures yet" : "No \(model.filter.rawValue.lowercased()) yet")
                    .font(.system(size: 15, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(list) { entry in
                            item(entry).id(entry.id)
                        }
                    }
                    .padding(.horizontal, 60)
                }
                .onAppear {
                    DispatchQueue.main.async { proxy.scrollTo(model.selection, anchor: .center) }
                }
                .onChange(of: model.selection) { _, id in
                    withAnimation(Motion.snap) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func item(_ entry: HistoryEntry) -> some View {
        let selected = entry.id == model.selection
        let height: CGFloat = 230
        let width = min(max(height * entry.aspect, 170), 420)
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return VStack(spacing: 18) {
            ZStack {
                Color.white.opacity(0.06)
                if let image = history.thumbnail(for: entry) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: entry.kind == .video || entry.kind == .studio ? "film" : "photo").font(.largeTitle).foregroundStyle(.secondary)
                }
                if entry.kind != .screenshot {
                    Text(entry.kind == .studio ? "STUDIO" : entry.kind == .video ? "VIDEO" : "GIF")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(12)
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 31, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 5)
                        .padding(-7)
                }
            }
            .contentShape(shape)
            .onTapGesture(count: 2) {
                model.selection = entry.id
                model.restore()
            }
            .onTapGesture { model.selection = entry.id }
            .help(entry.date.formatted(date: .abbreviated, time: .shortened))
            Button(action: model.restore) {
                Label("Restore", systemImage: "return")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.accentColor))
            }
            .buttonStyle(PressableStyle())
            .opacity(selected ? 1 : 0)
            .disabled(!selected)
            .help("Restore to Quick Preview (Return)")
        }
        .animation(Motion.fade, value: selected)
        .padding(.top, 8)
    }
}

/// A full-screen panel that holds the history band and closes on Esc or a click outside it.
@MainActor
final class HistoryOverlay {
    let model: HistoryModel
    private let panel: CapturePanel

    init(history: CaptureHistory, on screen: NSScreen?) {
        model = HistoryModel(history: history)
        let frame = (screen ?? NSScreen.main)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        panel = CapturePanel.overlay(frame, title: "Capture History", level: .modalPanel)
        panel.contentView = NSHostingView(rootView: HistoryView(model: model))
        panel.setFrame(frame, display: false)
        panel.onKey = { [weak self] event in self?.key(event) ?? false }
    }

    var isVisible: Bool { panel.isVisible }

    func show() {
        panel.fadeIn(makeKey: true)
    }

    func close() {
        panel.fadeOut()
    }

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: model.onClose?()
        case kVK_LeftArrow: model.move(by: -1)
        case kVK_RightArrow: model.move(by: 1)
        case kVK_Return, kVK_ANSI_KeypadEnter: model.restore()
        case kVK_Delete, kVK_ForwardDelete: model.deleteSelected()
        case kVK_Tab: model.cycleFilter()
        default: return false
        }
        return true
    }
}
