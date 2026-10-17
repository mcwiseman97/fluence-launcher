import AppKit

/// A way of getting a finished screenshot onto the phone. iCloud Drive is the only one for now;
/// another (a push service, say) is one more type that conforms to this.
protocol ScreenshotDeliveryChannel: Sendable {
    /// Shown in Settings and in error messages.
    var name: String { get }
    /// Sends the PNG at `file` on its way and returns where it ended up, when that is a place on this Mac.
    @discardableResult func deliver(_ file: URL, name: String) throws -> URL?
}

/// Saves into a folder in iCloud Drive, which the Files app on the phone shows under iCloud Drive.
struct ICloudDriveChannel: ScreenshotDeliveryChannel {
    static let folderName = "Fluence Screenshots"

    enum Failure: LocalizedError {
        case driveUnavailable
        var errorDescription: String? {
            "iCloud Drive isn't turned on for this Mac. Turn it on in System Settings › Apple Account › iCloud › Drive."
        }
    }

    let name = "iCloud Drive"

    static var drive: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }
    static var folder: URL { drive.appendingPathComponent(folderName, isDirectory: true) }

    func deliver(_ file: URL, name: String) throws -> URL? {
        let files = FileManager.default
        guard files.fileExists(atPath: Self.drive.path) else { throw Failure.driveUnavailable }
        try files.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let destination = ScreenshotSettings.uniqueURL(in: Self.folder, name: name)
        try files.moveItem(at: file, to: destination)
        return destination
    }
}

/// The word "Screenshot" in the menu bar for as long as a capture for the phone is under way.
/// It is always shown: there is deliberately no setting that hides it.
@MainActor
private final class CaptureIndicator {
    private var item: NSStatusItem?

    func show() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.behavior = []
        item.button?.title = "Screenshot"
        item.button?.toolTip = "Fluence Launcher is capturing a screenshot to send to your phone. Press Esc to cancel."
        item.button?.setAccessibilityLabel("Screenshot")
        item.button?.setAccessibilityIdentifier("screenshot-capture-indicator")
        self.item = item
    }

    func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }
}

/// Send Screenshot to Phone: drag out part of the screen with Fluence's own overlay, and the picture goes to the
/// phone through a delivery channel. Any other capture can be sent the same way from its card.
@MainActor
final class SendToPhoneService {
    static let shared = SendToPhoneService()

    var channel: any ScreenshotDeliveryChannel = ICloudDriveChannel()
    private let indicator = CaptureIndicator()
    private(set) var isCapturing = false

    func capture() {
        guard !isCapturing else { return }
        guard ScreenGrabber.hasPermission else {
            ScreenGrabber.requestPermission()
            return
        }
        isCapturing = true
        indicator.show()
        let started = ScreenshotService.shared.choose(.phone, windowMode: false, cancelled: { [weak self] in self?.finish() }) { [weak self] image, rect, context in
            guard let self else { return }
            CaptureFlash.show(rect)
            self.send(image, context: context) { ok in
                self.finish()
                if ok, ScreenshotSettings.showQuickAccess, let saved = self.lastDelivered {
                    QuickAccessController.shared.show(ShotItem(image: image, fileURL: saved, context: context))
                }
            }
        }
        if !started { finish() }
    }

    private var lastDelivered: URL?

    private var isSending = false

    private func finish() {
        isCapturing = false
        indicator.hide()
    }

    /// Encodes the picture as PNG off the main thread and hands it to the channel.
    func send(_ image: NSImage, context: ScreenshotSettings.NameContext = .init(), done: @escaping @MainActor (Bool) -> Void) {
        guard let cg = image.bestCGImage else { done(false); return }
        isSending = true
        let channel = channel
        let file = ScreenshotService.scratchFolder.appendingPathComponent("phone-\(UUID().uuidString).png")
        let name = ScreenshotSettings.newFileName(format: .png, context: context)
        Task.detached(priority: .userInitiated) {
            var result: Result<URL?, Error>
            do {
                guard let data = ScreenshotSettings.encode(cg, as: .png) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: file, options: .atomic)
                result = .success(try channel.deliver(file, name: name))
            } catch {
                try? FileManager.default.removeItem(at: file)
                result = .failure(error)
            }
            await MainActor.run {
                let service = SendToPhoneService.shared
                service.isSending = false
                switch result {
                case .success(let url):
                    service.lastDelivered = url
                    CaptureToast.show("Sent to \(channel.name)", symbol: "iphone.and.arrow.forward")
                    done(true)
                case .failure(let error):
                    Self.report("The screenshot wasn't sent to \(channel.name).", error.localizedDescription)
                    done(false)
                }
            }
        }
    }

    private static func report(_ title: String, _ detail: String) {
        NSLog("Send to phone: %@ %@", title, detail)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
