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

    @ObservationIgnored var context: ModelContext?
    @ObservationIgnored private var connection: NSXPCConnection?

    var limits: ClipboardLimits { ClipboardLimits(maxItems: maxItems, maxAgeDays: maxAgeDays > 0 ? maxAgeDays : nil, skipSecrets: skipSecrets) }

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

    func receive(text: String?, imagePNG: Data?, sourceApp: String?) {
        guard !isPaused, let context else { return }
        let isText = !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A picture is written through a context of its own that is then let go. Saved through the long-lived
        // context, every picture copied would stay in memory in full until the app quit.
        let target = isText ? context : ModelContext(context.container)
        _ = try? ClipboardStore(context: target).record(text: text, imageData: imagePNG, sourceApp: sourceApp, limits: limits)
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

    func clearHistory(keepPinned: Bool = true) {
        guard let context else { return }
        try? ClipboardStore(context: context).deleteAll(keepPinned: keepPinned)
    }
}

/// Receives what the service reports. Called on an XPC queue, so it hops to the main actor.
final class ClipboardClient: NSObject, ClipboardClientProtocol, @unchecked Sendable {
    func clipboardDidChange(text: String?, imagePNG: Data?, sourceApp: String?) {
        Task { @MainActor in
            ClipboardMonitor.shared.receive(text: text, imagePNG: imagePNG, sourceApp: sourceApp)
        }
    }
}
