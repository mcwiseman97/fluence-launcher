import AppKit
import FluenceData
import FluenceXPC
import Observation
import SwiftData

/// The launcher's side of the clipboard watcher. It opens a connection to the
/// XPC service only while Clipboard History is on, stores what the service
/// reports, and invalidates the connection when the tool is switched off, which
/// makes the service process exit.
@MainActor
@Observable
final class ClipboardMonitor {
    static let shared = ClipboardMonitor()

    private(set) var isRunning = false
    /// The service's process id, proof that it is a separate process.
    private(set) var servicePID: Int32?
    private(set) var lastError: String?

    var isPaused: Bool = UserDefaults.standard.bool(forKey: "clipboardPaused") {
        didSet {
            UserDefaults.standard.set(isPaused, forKey: "clipboardPaused")
            (connection?.remoteObjectProxy as? ClipboardWatcherProtocol)?.setPaused(isPaused)
        }
    }

    /// Apps whose copies are never recorded, on top of password managers.
    var ignoredApps: [String] {
        get { UserDefaults.standard.stringArray(forKey: "clipboardIgnoredApps") ?? [] }
        set {
            UserDefaults.standard.set(newValue, forKey: "clipboardIgnoredApps")
            (connection?.remoteObjectProxy as? ClipboardWatcherProtocol)?.setIgnoredApps(newValue)
        }
    }

    /// 0 keeps history forever.
    var maxAgeDays: Int {
        get { UserDefaults.standard.integer(forKey: "clipboardMaxAgeDays") }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardMaxAgeDays") }
    }

    var skipSecrets: Bool {
        get { UserDefaults.standard.object(forKey: "clipboardSkipSecrets") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardSkipSecrets") }
    }

    var maxItems: Int {
        get { UserDefaults.standard.object(forKey: "clipboardMaxItems") as? Int ?? 500 }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardMaxItems") }
    }

    /// Take tracking parameters out of copied links (utm_*, fbclid, gclid …).
    var cleanLinks: Bool {
        get { UserDefaults.standard.object(forKey: "clipboardCleanLinks") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardCleanLinks") }
    }

    /// Never record a copy that holds an adult link.
    var blockAdultLinks: Bool {
        get { UserDefaults.standard.object(forKey: "clipboardBlockAdult") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardBlockAdult") }
    }

    /// Sites whose links, and copies made on their pages, are never recorded.
    var excludedSites: [String] {
        get { UserDefaults.standard.stringArray(forKey: "clipboardExcludedSites") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardExcludedSites") }
    }

    /// The format a color is copied or pasted in when none is chosen.
    var defaultColorFormat: ColorFormat {
        get { ColorFormat(rawValue: UserDefaults.standard.string(forKey: "clipboardColorFormat") ?? "") ?? .hex }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "clipboardColorFormat") }
    }

    @ObservationIgnored var context: ModelContext?
    @ObservationIgnored private var connection: NSXPCConnection?

    var limits: ClipboardLimits {
        ClipboardLimits(maxItems: maxItems, maxAgeDays: maxAgeDays > 0 ? maxAgeDays : nil, skipSecrets: skipSecrets,
                        cleanLinks: cleanLinks, blockAdultLinks: blockAdultLinks, excludedSites: excludedSites)
    }

    /// Gives history from before the columns a category, a small batch at a time off the main context, so even a
    /// long history is never held in memory whole. Does nothing once every item has one.
    func migrateHistory() {
        guard let container = context?.container else { return }
        Task { @MainActor in
            while true {
                let batch = ModelContext(container)
                let changed = (try? ClipboardStore(context: batch).migrateCategories(batch: 150)) ?? 0
                if changed == 0 { break }
                await Task.yield()
            }
        }
    }

    func start() {
        guard connection == nil else { return }
        let connection = NSXPCConnection(serviceName: clipboardWatcherServiceName)
        connection.remoteObjectInterface = NSXPCInterface(with: ClipboardWatcherProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: ClipboardClientProtocol.self)
        connection.exportedObject = ClipboardClient()
        connection.invalidationHandler = { [weak self, weak connection] in
            Task { @MainActor in self?.connectionEnded(connection) }
        }
        connection.resume()
        self.connection = connection

        let failed: @Sendable (Error) -> Void = { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in self?.lastError = message }
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler(failed) as? ClipboardWatcherProtocol else { return }
        proxy.start(pollInterval: 0.5) { [weak self] ok in
            Task { @MainActor in
                self?.isRunning = ok
                self?.lastError = ok ? nil : "The clipboard watcher could not start."
            }
        }
        proxy.setPaused(isPaused)
        proxy.setIgnoredApps(ignoredApps)
        proxy.processIdentifier { [weak self] pid in
            Task { @MainActor in self?.servicePID = pid }
        }
    }

    /// Closing the connection ends the service process: nothing runs while the tool is off.
    func stop() {
        let connection = connection
        self.connection = nil
        connection?.invalidate()
        isRunning = false
        servicePID = nil
    }

    /// Only the current connection ending matters: an old one reporting its
    /// invalidation late must not clear a newer connection.
    private func connectionEnded(_ ended: NSXPCConnection?) {
        guard ended != nil, ended === connection else { return }
        connection = nil
        isRunning = false
        servicePID = nil
    }

    func receive(text: String?, imagePNG: Data?, filePaths: [String] = [], sourceApp: String?, sourceURL: String? = nil) {
        guard !isPaused, let context else { return }
        let isText = filePaths.isEmpty && !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A picture is written through a context of its own that is then let go. Saved through the long-lived
        // context, every picture copied would stay in memory in full until the app quit.
        let target = isText || !filePaths.isEmpty ? context : ModelContext(context.container)
        _ = try? ClipboardStore(context: target).record(text: text, imageData: imagePNG, filePaths: filePaths, sourceApp: sourceApp,
                                                        sourceURL: sourceURL, limits: limits)
    }

    /// `--clipboard-soak <count>`: records that many generated pictures the way copies are recorded, for memory tests.
    func soak(count: Int) {
        for index in 0..<count {
            let image = NSImage(size: NSSize(width: 1500, height: 950), flipped: false) { rect in
                NSColor(hue: CGFloat(index % 30) / 30, saturation: 0.6, brightness: 0.8, alpha: 1).setFill(); rect.fill()
                // Noise, so the PNG is a few megabytes like a real screenshot rather than a few bytes.
                for _ in 0..<6000 {
                    NSColor(white: .random(in: 0...1), alpha: 1).setFill()
                    NSRect(x: .random(in: 0...1490), y: .random(in: 0...940), width: 10, height: 10).fill()
                }
                return true
            }
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            receive(text: nil, imagePNG: png, sourceApp: nil)
        }
        NSLog("clipboard-soak: recorded %d pictures", count)
    }

    /// `--clipboard-seed <folder>`: records a spread of text, code, links, colors, files and pictures the way copies are
    /// recorded, so the columns can be looked at in a test copy. Files are made inside `folder`.
    func seedSamples(in folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ name: String, _ data: Data = Data("sample".utf8)) -> String {
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            return url.path
        }
        func picture(_ hue: CGFloat, _ width: Int = 640, _ height: Int = 420) -> Data {
            let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
                NSGradient(colors: [NSColor(hue: hue, saturation: 0.7, brightness: 0.95, alpha: 1), NSColor(hue: hue + 0.12, saturation: 0.8, brightness: 0.55, alpha: 1)])?.draw(in: rect, angle: 40)
                return true
            }
            guard let tiff = image.tiffRepresentation else { return Data() }
            return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) ?? Data()
        }
        let subfolder = folder.appendingPathComponent("Project Files")
        try? fm.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let png = make("photo.png", picture(0.55))
        let png2 = make("poster.png", picture(0.05))
        let movie = make("clip.mov"), song = make("song.mp3")
        let report = make("Quarterly report.pdf"), notes = make("notes.txt"), sheet = make("budget.xlsx")

        let texts = [
            "Remember to send the updated invoice to Dana before Friday, and cc accounting.",
            "Meeting notes: the launch moved to the 14th. Design review is Tuesday; ship the beta after QA signs off.",
            "A short note",
        ]
        let code = [
            "func greet(name: String) -> String {\n    let message = \"Hello, \\(name)!\"\n    return message\n}",
            "def total(items):\n    # sum the prices\n    return sum(i.price for i in items if i.price > 0)\n\nprint(total([]))",
            "{\n  \"name\": \"fluence\",\n  \"version\": 2,\n  \"tags\": [\"launcher\", \"clipboard\"],\n  \"private\": true\n}",
            "SELECT id, name, created_at FROM users WHERE active = 1 ORDER BY created_at DESC LIMIT 20;",
            "<div class=\"card\">\n  <h2 id=\"title\">Hello</h2>\n  <a href=\"/docs\">Docs</a>\n</div>",
            "git commit -m \"Add clipboard columns\" && git push --force-with-lease origin main",
            ".card {\n  display: flex;\n  color: #3A7BD5;\n  margin: 0 auto;\n}",
        ]
        let links = [
            "https://www.apple.com/macos/?utm_source=newsletter&utm_medium=email&fbclid=IwAR123&campaign=spring",
            "https://youtu.be/dQw4w9WgXcQ?si=abcDEF123&t=43",
            "https://example.com/blog/post?gclid=Cj0KCQ&id=42",
            "https://developer.apple.com/documentation/swiftui",
        ]
        let colors = ["#3A7BD5", "rgb(255, 99, 71)", "hsl(150, 60%, 45%)", "oklch(70% 0.15 30)", "lab(54.29% 80.8 69.89)",
                      "UIColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1)", "Color(red: 0.2, green: 0.8, blue: 0.6)", "#FF880080",
                      "cmyk(0%, 50%, 100%, 0%)", "hwb(280 10% 20%)"]
        for text in texts + code + links + colors { receive(text: text, imagePNG: nil, sourceApp: "com.apple.Safari") }
        for hue in stride(from: 0.0, to: 0.9, by: 0.3) { receive(text: nil, imagePNG: picture(hue, 800, 500), sourceApp: "com.apple.Preview") }
        receive(text: nil, imagePNG: nil, filePaths: [report], sourceApp: "com.apple.finder")
        receive(text: nil, imagePNG: nil, filePaths: [notes, report, sheet, make("a.csv"), make("b.csv")], sourceApp: "com.apple.finder")
        receive(text: nil, imagePNG: nil, filePaths: [subfolder.path], sourceApp: "com.apple.finder")
        receive(text: nil, imagePNG: nil, filePaths: [png], sourceApp: "com.apple.finder")
        receive(text: nil, imagePNG: nil, filePaths: [png, png2, movie], sourceApp: "com.apple.finder")
        receive(text: nil, imagePNG: nil, filePaths: [song], sourceApp: "com.apple.finder")
        // These must leave no trace.
        receive(text: "https://www.pornhub.com/view_video.php?viewkey=abc", imagePNG: nil, sourceApp: "com.apple.Safari")
        receive(text: "sk-abcdefghijklmnopqrstuvwxyz123456", imagePNG: nil, sourceApp: nil)
        NSLog("clipboard-seed: done")
    }

    func clearHistory(keepPinned: Bool = true) {
        guard let context else { return }
        try? ClipboardStore(context: context).deleteAll(keepPinned: keepPinned)
    }
}

/// Receives what the service reports. Called on an XPC queue, so it hops to the main actor.
final class ClipboardClient: NSObject, ClipboardClientProtocol, @unchecked Sendable {
    func clipboardDidChange(text: String?, imagePNG: Data?, filePaths: [String], sourceApp: String?, sourceURL: String?) {
        Task { @MainActor in
            ClipboardMonitor.shared.receive(text: text, imagePNG: imagePNG, filePaths: filePaths, sourceApp: sourceApp, sourceURL: sourceURL)
        }
    }
}
