import AppKit
import Observation

/// One picture taken by the screenshot tool, on its way through the preview card and the editor.
@MainActor
@Observable
final class ShotItem: Identifiable {
    let id = UUID()
    var image: NSImage
    /// Where it was saved, once it has been.
    var fileURL: URL?
    /// A pinned preview stays on screen until it is unpinned or closed.
    var isPinned = false

    init(image: NSImage, fileURL: URL? = nil) {
        self.image = image
        self.fileURL = fileURL
    }

    var pixelSize: CGSize {
        if let rep = image.representations.first, rep.pixelsWide > 0 { return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
        return image.size
    }
}

/// Takes screenshots and decides what happens to them: copied, saved, shown in a preview card.
@MainActor
final class ScreenshotService {
    static let shared = ScreenshotService()
    static let delayKey = "screenshotDelay"
    private static let recentKey = "screenshotRecent"

    private var overlay: CaptureOverlay?
    private var countdown: CountdownHUD?
    private var busy = false
    private(set) var lastShot: ShotItem?
    private var lastArea: (rect: CGRect, screen: NSScreen)?

    var delay: Int { UserDefaults.standard.integer(forKey: Self.delayKey) }

    /// True while choosing what to capture or counting down. Popups that close when they lose focus (the launcher,
    /// the menu bar panel, Dock widgets) stay open meanwhile, so they can be part of the picture.
    var holdsWindowsOpen: Bool { overlay != nil || busy }

    /// Saved screenshots that still exist, newest first.
    var recent: [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        return paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Entry points

    func captureArea() { select(windowMode: false) }
    func captureWindow() { select(windowMode: true) }

    func captureFullscreen() {
        guard ready() else { return }
        let screen = ScreenGrabber.screen(containing: NSEvent.mouseLocation) ?? NSScreen.screens[0]
        busy = true
        afterDelay { [self] in
            Task { @MainActor in
                let image = await ScreenGrabber.captureFullScreen(screen)
                finishCapture(image)
            }
        }
    }

    func repeatLastArea() {
        guard let last = lastArea, NSScreen.screens.contains(last.screen) else { captureArea(); return }
        guard ready() else { return }
        busy = true
        afterDelay { [self] in
            Task { @MainActor in
                finishCapture(await ScreenGrabber.capture(rect: last.rect, on: last.screen))
            }
        }
    }

    /// Opens the editor on the most recent screenshot, or on an image on the clipboard.
    func annotateLast() {
        if let shot = lastShot {
            AnnotationEditor.open(shot)
        } else if let url = recent.first, let image = NSImage(contentsOf: url) {
            AnnotationEditor.open(ShotItem(image: image, fileURL: url))
        } else if let image = NSImage(pasteboard: .general) {
            AnnotationEditor.open(ShotItem(image: image))
        } else {
            NSSound.beep()
        }
    }

    // MARK: Capturing

    private func ready() -> Bool {
        guard !busy, overlay == nil else { return false }
        guard ScreenGrabber.hasPermission else {
            ScreenGrabber.requestPermission()
            return false
        }
        return true
    }

    private func select(windowMode: Bool) {
        guard ready() else { return }
        let overlay = CaptureOverlay()
        self.overlay = overlay
        overlay.begin(startInWindowMode: windowMode) { [weak self] selection in
            guard let self else { return }
            self.overlay = nil
            guard let selection else { return }
            self.busy = true
            // A moment for the dim layer to leave, then the optional countdown.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
                afterDelay {
                    Task { @MainActor [self] in
                        switch selection {
                        case .area(let rect, let screen):
                            lastArea = (rect, screen)
                            finishCapture(await ScreenGrabber.capture(rect: rect, on: screen))
                        case .window(let window):
                            finishCapture(await ScreenGrabber.capture(windowID: window.id))
                        }
                    }
                }
            }
        }
    }

    private func afterDelay(_ work: @escaping @MainActor () -> Void) {
        let seconds = delay
        guard seconds > 0 else { work(); return }
        let hud = CountdownHUD()
        countdown = hud
        hud.run(seconds: seconds) { [weak self] in
            self?.countdown = nil
            work()
        }
    }

    private func finishCapture(_ image: NSImage?) {
        busy = false
        guard let image else {
            NSSound.beep()
            return
        }
        deliver(image)
    }

    // MARK: After the capture

    private func deliver(_ image: NSImage) {
        let shot = ShotItem(image: image)
        if ScreenshotSettings.copyToClipboard { Self.copy(image) }
        if ScreenshotSettings.autoSave { shot.fileURL = save(image) }
        if ScreenshotSettings.playSound { Self.playShutter() }
        lastShot = shot
        if ScreenshotSettings.showQuickAccess {
            QuickAccessController.shared.show(shot)
        }
    }

    /// After an edit is saved, the clipboard follows when "copy" is on.
    static func copyIfWanted(_ image: NSImage) {
        if ScreenshotSettings.copyToClipboard { copy(image) }
    }

    static func copy(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    /// Writes the picture into the screenshots folder under a fresh name.
    @discardableResult
    func save(_ image: NSImage) -> URL? {
        let folder = ScreenshotSettings.folder
        let format = ScreenshotSettings.format
        guard let data = ScreenshotSettings.encode(image, as: format) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = ScreenshotSettings.uniqueURL(in: folder, name: ScreenshotSettings.newFileName(format: format))
            try data.write(to: url, options: .atomic)
            remember(url)
            return url
        } catch {
            NSLog("Screenshot save failed: %@", error.localizedDescription)
            return nil
        }
    }

    /// Replaces an existing file with an edited picture (same format as the file).
    func overwrite(_ url: URL, with image: NSImage) -> Bool {
        let format: ScreenshotSettings.Format = url.pathExtension.lowercased() == "jpg" ? .jpg : .png
        guard let data = ScreenshotSettings.encode(image, as: format) else { return false }
        do { try data.write(to: url, options: .atomic); return true } catch { return false }
    }

    private func remember(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(24)), forKey: Self.recentKey)
    }

    private static func playShutter() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if let sound = NSSound(contentsOfFile: path, byReference: true) { sound.play() } else { NSSound(named: "Pop")?.play() }
    }
}

/// A small countdown pill shown in the middle of the main screen before a delayed capture.
@MainActor
private final class CountdownHUD {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var remaining = 0
    private var timer: Timer?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 96, height: 96), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        let box = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        box.layer?.cornerRadius = 26
        label.font = .systemFont(ofSize: 44, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 22, width: 96, height: 54)
        box.addSubview(label)
        panel.contentView = box
    }

    func run(seconds: Int, done: @escaping @MainActor () -> Void) {
        remaining = seconds
        label.stringValue = "\(remaining)"
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.frame.midX - 48, y: screen.frame.midY - 48))
        }
        panel.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.remaining -= 1
                if self.remaining <= 0 {
                    self.timer?.invalidate()
                    self.panel.orderOut(nil)
                    // Let the pill leave the screen before the picture is taken.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { done() } }
                } else {
                    self.label.stringValue = "\(self.remaining)"
                }
            }
        }
    }
}
