import AppKit
import ImageIO
import QuickLookThumbnailing
import QuickLookUI
import FluenceApps
import FluenceData
import FluenceTools
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Helpers

/// Friendly names for the apps a copy came from.
@MainActor
enum SourceNames {
    private static var cache: [String: String] = [:]

    static func name(for bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
        cache[bundleID] = name
        return name
    }
}

/// Pictures in the clipboard history, read without leaving them in memory.
///
/// An entry's picture is kept in a file of its own. Reading it through the list's own entry would keep the whole
/// file in memory for as long as the app runs, once for every picture ever scrolled past. So it is read through a
/// short-lived context instead, made into a small image, and let go.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 100
        return cache
    }()
    /// Full-size previews are large; only the last few looked at are kept.
    private static let previews: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 2
        return cache
    }()

    /// The picture's file contents, held only by the caller.
    static func data(for id: UUID) -> Data? {
        guard let container = ClipboardMonitor.shared.context?.container else { return nil }
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.imageData
    }

    /// The picture no larger than `pixels` on its longer side, decoded straight to that size.
    private static func scaled(_ data: Data, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
    }

    static func image(for entry: ClipboardEntry, side: CGFloat = 32) -> NSImage? {
        guard entry.kind == "image" else { return nil }
        let key = "\(entry.id.uuidString)-\(Int(side))" as NSString
        IdleOffloader.shared.touch("clipboardThumbs")
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = data(for: entry.id),
              let thumb = scaled(data, pixels: Int(side * (NSScreen.main?.backingScaleFactor ?? 2))) else { return nil }
        cache.setObject(thumb, forKey: key)
        return thumb
    }

    /// Lets the large previews go when the history is closed.
    static func releasePreviews() { previews.removeAllObjects() }
    static func releaseAll() {
        cache.removeAllObjects(); previews.removeAllObjects()
        FileThumbnails.releaseAll()
        CodeHighlighter.releaseAll()
    }

    /// The picture at a size that fills the preview pane, not the size it was copied at.
    static func preview(for entry: ClipboardEntry) -> NSImage? {
        guard entry.kind == "image" else { return nil }
        IdleOffloader.shared.touch("clipboardThumbs")
        if let hit = previews.object(forKey: entry.id as NSUUID) { return hit }
        guard let data = data(for: entry.id), let image = scaled(data, pixels: 1100) else { return nil }
        previews.setObject(image, forKey: entry.id as NSUUID)
        return image
    }
}

// MARK: - Files

/// Icons and thumbnails of the files and folders in the history. Only the ones on screen are made, and all of
/// them are let go when the history closes or the app has been idle.
@MainActor
enum FileThumbnails {
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>(); cache.countLimit = 200; return cache
    }()
    private static let thumbs: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>(); cache.countLimit = 120; return cache
    }()

    /// The file's Finder icon (its extension's, when the file is gone).
    static func icon(for path: String) -> NSImage {
        let key = path as NSString
        if let hit = icons.object(forKey: key) { return hit }
        let image = FileManager.default.fileExists(atPath: path)
            ? NSWorkspace.shared.icon(forFile: path)
            : NSWorkspace.shared.icon(for: UTType(filenameExtension: (path as NSString).pathExtension) ?? .data)
        image.size = NSSize(width: 64, height: 64)
        icons.setObject(image, forKey: key)
        return image
    }

    /// A picture of the file's contents: the image itself, a frame of a video, the artwork of a song.
    static func thumbnail(for path: String, side: CGFloat) async -> NSImage? {
        let key = "\(path)-\(Int(side))" as NSString
        IdleOffloader.shared.touch("clipboardThumbs")
        if let hit = thumbs.object(forKey: key) { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side), scale: scale,
                                                    representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = representation.nsImage
        thumbs.setObject(image, forKey: key)
        return image
    }

    static func releaseAll() { icons.removeAllObjects(); thumbs.removeAllObjects() }
}

@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        cache[bundleID] = icon
        return icon
    }
}

// MARK: - Keys and preview

/// Receives the history's key presses through a local monitor, so they work whether or not the search field holds
/// focus (a view opened by a gesture can come up before SwiftUI has placed focus).
@MainActor
final class ClipboardKeys {
    var items: [ClipboardEntry] = []
    private var token: Any?

    func install(_ handler: @escaping @MainActor (NSEvent) -> Bool) {
        remove()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handler(event) } ? nil : event
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}

/// The history's preview: a large Quick Look window of its own, centred on the screen and not bound by the
/// launcher's size. It never takes the keys, so the launcher stays up behind it and keeps handling Space, Esc
/// and the arrows.
@MainActor
final class ClipboardPreviewWindow {
    private var panel: NSPanel?
    private var current: URL?
    var isOpen: Bool { panel?.isVisible == true }

    func show(_ url: URL) {
        guard current != url || !isOpen else { return }
        close()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        let size = CGSize(width: min(1100, area.width * 0.78), height: min(860, area.height * 0.82))
        let panel = PreviewPanel(contentRect: NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                                     width: size.width, height: size.height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: QuickLookCard(url: url, close: { [weak self] in self?.close() }).padding(8))
        panel.orderFrontRegardless()
        self.panel = panel
        current = url
    }

    func close() {
        if let root = panel?.contentView { QLPreviewView.closeAll(in: root) }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        current = nil
    }

    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

/// Makes the window this view is in the key window when it appears, then runs `ready`.
struct KeyWindowEnsurer: NSViewRepresentable {
    let ready: () -> Void

    func makeNSView(context: Context) -> NSView { Anchor(ready: ready) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        let ready: () -> Void
        init(ready: @escaping () -> Void) { self.ready = ready; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, window.isVisible else { return }
                if !window.isKeyWindow { window.makeKey() }
                self?.ready()
            }
        }
    }
}

/// Files a history item can be previewed from: its picture, its text, the file a copied path points to, or a
/// bookmark for a link. They live in a private temporary folder that is emptied when the history closes.
@MainActor
enum ClipboardPreviewFiles {
    private static var folder: URL?

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    static func url(for entry: ClipboardEntry) -> URL? {
        if entry.kind == "image" {
            guard let data = Thumbnails.data(for: entry.id) else { return nil }
            var ext = "png"
            if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
               let preferred = UTType(type as String)?.preferredFilenameExtension { ext = preferred }
            return write(data, name: "Clipboard Image.\(ext)", id: entry.id)
        }
        if entry.kind == "files" {
            return entry.filePaths.first { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        }
        guard let text = entry.text, !text.isEmpty else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch entry.clipCategory {
        case .link:
            if let first = trimmed.split(whereSeparator: \.isNewline).first, let link = URL(string: String(first)),
               ["http", "https"].contains(link.scheme?.lowercased()) {
                let plist: [String: Any] = ["URL": link.absoluteString]
                if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                    return write(data, name: "Link.webloc", id: entry.id)
                }
            }
        case .color:
            // The preview of a color lists it in every format.
            if let color = ColorParser.parse(trimmed) {
                let lines = ColorFormat.allCases.map { "\($0.title.padding(toLength: 20, withPad: " ", startingAt: 0))\($0.string(for: color))" }
                return write(Data(lines.joined(separator: "\n").utf8), name: "Color.txt", id: entry.id)
            }
        case .code:
            return write(Data(text.utf8), name: "Clipboard Code.\(fileExtension(for: entry.language))", id: entry.id)
        default:
            let path = (trimmed as NSString).expandingTildeInPath
            if !trimmed.contains("\n"), trimmed.hasPrefix("/") || trimmed.hasPrefix("~/"), FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return write(Data(text.utf8), name: "Clipboard Text.txt", id: entry.id)
    }

    /// The extension that makes Quick Look color a code preview the right way.
    static func fileExtension(for language: String?) -> String {
        switch language ?? "" {
        case "swift": "swift"
        case "javascript": "js"
        case "typescript": "ts"
        case "python": "py"
        case "shell": "sh"
        case "json": "json"
        case "html": "html"
        case "xml": "xml"
        case "css": "css"
        case "sql": "sql"
        case "c": "c"
        case "cpp": "cpp"
        case "java": "java"
        case "kotlin": "kt"
        case "go": "go"
        case "rust": "rs"
        case "ruby": "rb"
        case "php": "php"
        default: "txt"
        }
    }

    private static func write(_ data: Data, name: String, id: UUID) -> URL? {
        if folder == nil {
            let new = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceClipboardPreview-\(UUID().uuidString)")
            do { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
            folder = new
        }
        guard let folder else { return nil }
        // One folder per item so a name never collides and the preview follows the selection.
        let directory = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        do { try data.write(to: file, options: .atomic) } catch { return nil }
        return file
    }
}

