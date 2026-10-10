import AppKit
import FluenceXPC

/// The clipboard watcher: a separate process (an XPC service) that does nothing
/// except notice pasteboard changes. The launcher starts it only while the
/// Clipboard History tool is on and closes the connection when it is turned
/// off, which makes this process exit, so a disabled tool costs no CPU or memory.
final class Watcher: NSObject, ClipboardWatcherProtocol, @unchecked Sendable {
    private let connection: NSXPCConnection
    private let queue = DispatchQueue(label: "clipboard-watcher")
    private var timer: DispatchSourceTimer?
    private var lastChange = NSPasteboard.general.changeCount
    private var paused = false
    private var ignoredApps: Set<String> = []

    init(connection: NSXPCConnection) {
        self.connection = connection
        super.init()
    }

    func start(pollInterval: Double, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            timer?.cancel()
            // Whatever is already on the pasteboard is not history.
            lastChange = NSPasteboard.general.changeCount
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
            reply(true)
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [self] in
            self.paused = paused
            // Copies made while paused are never recorded.
            lastChange = NSPasteboard.general.changeCount
        }
    }

    func setIgnoredApps(_ bundleIdentifiers: [String]) {
        queue.async { [self] in ignoredApps = Set(bundleIdentifiers) }
    }

    func stop() {
        queue.async { [self] in timer?.cancel(); timer = nil }
    }

    func processIdentifier(reply: @escaping @Sendable (Int32) -> Void) {
        reply(ProcessInfo.processInfo.processIdentifier)
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChange else { return }
        lastChange = pasteboard.changeCount
        guard !paused else { return }

        let types = pasteboard.types?.map(\.rawValue) ?? []
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard !ClipboardPolicy.shouldIgnore(types: types, sourceApp: source, extraIgnoredApps: ignoredApps) else { return }

        let client = connection.remoteObjectProxyWithErrorHandler { _ in } as? ClipboardClientProtocol
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            client?.clipboardDidChange(text: text, imagePNG: nil, sourceApp: source)
        } else if let png = pasteboardPNG(pasteboard) {
            client?.clipboardDidChange(text: nil, imagePNG: png, sourceApp: source)
        }
    }

    private func pasteboardPNG(_ pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ClipboardWatcherProtocol.self)
        connection.remoteObjectInterface = NSXPCInterface(with: ClipboardClientProtocol.self)
        let watcher = Watcher(connection: connection)
        connection.exportedObject = watcher
        // When the launcher closes its connection (tool switched off, or the
        // app quit) there is nothing left to do, so the process exits.
        connection.invalidationHandler = { exit(0) }
        connection.interruptionHandler = { exit(0) }
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
