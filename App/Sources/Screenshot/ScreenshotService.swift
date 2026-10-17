import AppKit
import Observation

/// One picture taken by the screenshot tool, on its way through the preview card and the editor.
@MainActor
@Observable
final class ShotItem: Identifiable {
    let id = UUID()
    var image: NSImage {
        didSet { makeThumbnail() }
    }
    /// A small copy for the preview card, so the card never resamples the full capture.
    private(set) var thumbnail: NSImage?
    /// Where it was saved, once it has been.
    var fileURL: URL?
    /// True while the file is being written in the background.
    var isSaving = false
    /// A pinned preview stays on screen until it is unpinned or closed.
    var isPinned = false
    /// Picked (⌘-click) to be combined with other previews.
    var isPickedForCombining = false
    /// The app and window it came from, for the file name and per-app folders.
    var context: ScreenshotSettings.NameContext

    init(image: NSImage, fileURL: URL? = nil, context: ScreenshotSettings.NameContext = .init()) {
        self.image = image
        self.fileURL = fileURL
        self.context = context
        makeThumbnail()
    }

    var pixelSize: CGSize {
        if let cg = image.bestCGImage { return CGSize(width: cg.width, height: cg.height) }
        return image.size
    }

    private func makeThumbnail() {
        guard let cg = image.bestCGImage else { thumbnail = image; return }
        let size = image.size
        // Cheap enough to do here for a few hundred pixels; avoids the card ever drawing a 5K bitmap.
        if let small = Thumbnailer.make(cg, maxPixel: 560) {
            thumbnail = NSImage(cgImage: small, size: size)
        } else {
            thumbnail = image
        }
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
    var holdsWindowsOpen: Bool { overlay != nil || busy || SendToPhoneService.shared.isCapturing }

    /// Saved screenshots that still exist, newest first.
    var recent: [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        return paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Entry points

    func captureArea() { choose(.screenshot, windowMode: false) { [self] image, rect, context in deliver(image, from: rect, context: context) } }
    func captureWindow() { choose(.screenshot, windowMode: true) { [self] image, rect, context in deliver(image, from: rect, context: context) } }

    func captureFullscreen() {
        guard ready() else { return }
        let screen = ScreenGrabber.screen(containing: NSEvent.mouseLocation) ?? NSScreen.screens[0]
        busy = true
        afterDelay(showing: screen.frame) { [self] in
            Task { @MainActor in
                let image = await ScreenGrabber.captureFullScreen(screen)
                finishCapture(image, from: screen.frame, context: WindowCatalog.context(at: nil))
            }
        }
    }

    func repeatLastArea() {
        guard let last = lastArea, NSScreen.screens.contains(last.screen) else { captureArea(); return }
        guard ready() else { return }
        busy = true
        afterDelay(showing: last.rect) { [self] in
            Task { @MainActor in
                let image = await ScreenGrabber.capture(rect: last.rect, on: last.screen)
                finishCapture(image, from: last.rect, context: WindowCatalog.context(at: CGPoint(x: last.rect.midX, y: last.rect.midY)))
            }
        }
    }

    /// Drag over some text on screen; it is read on this Mac and copied.
    func captureText() {
        choose(.text, windowMode: false) { image, rect, _ in
            CaptureFlash.show(rect)
            Task { @MainActor in
                if let text = await TextGrab.recognize(image) {
                    copyToPasteboard(text)
                    let lines = text.split(whereSeparator: \.isNewline).count
                    CaptureToast.show("Copied \(lines) line\(lines == 1 ? "" : "s") of text", symbol: "text.viewfinder")
                } else {
                    CaptureToast.show("No text found there", symbol: "text.viewfinder")
                }
            }
        }
    }

    func startRecording() {
        guard !ScreenRecorder.shared.isActive else { ScreenRecorder.shared.stop(); return }
        guard ready() else { return }
        let overlay = CaptureOverlay(purpose: .record)
        self.overlay = overlay
        overlay.begin(startInWindowMode: false) { [weak self] selection in
            self?.overlay = nil
            guard let selection else { return }
            ScreenRecorder.shared.start(selection)
        }
    }

    func startScrollingCapture() {
        guard !ScrollingCapture.shared.isActive else { return }
        guard ready() else { return }
        let overlay = CaptureOverlay(purpose: .scroll)
        self.overlay = overlay
        overlay.begin(startInWindowMode: false) { [weak self] selection in
            self?.overlay = nil
            guard case .area(let rect, let screen, _)? = selection else { return }
            ScrollingCapture.shared.start(rect: rect, on: screen)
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

    // MARK: Choosing and capturing

    private func ready() -> Bool {
        guard !busy, overlay == nil else { return false }
        guard ScreenGrabber.hasPermission else {
            ScreenGrabber.requestPermission()
            return false
        }
        return true
    }

    /// Shows the overlay, waits out the optional countdown, and hands over the picture with where it came from.
    /// A frozen area is cut from the still taken when the overlay opened, so nothing has to wait for the overlay
    /// to leave; a live capture leaves the overlay out by itself, so it doesn't wait either.
    /// `cancelled` is called when nothing ends up captured (Esc, a failed capture, a cancelled countdown).
    @discardableResult
    func choose(_ purpose: CapturePurpose, windowMode: Bool, cancelled: (@MainActor () -> Void)? = nil,
                then use: @escaping @MainActor (NSImage, CGRect, ScreenshotSettings.NameContext) -> Void) -> Bool {
        guard ready() else { return false }
        let overlay = CaptureOverlay(purpose: purpose)
        self.overlay = overlay
        overlay.begin(startInWindowMode: windowMode) { [weak self] selection in
            guard let self else { return }
            self.overlay = nil
            guard let selection else { cancelled?(); return }
            self.busy = true
            switch selection {
            case .area(let rect, let screen, let frozen):
                if purpose == .screenshot { self.lastArea = (rect, screen) }
                let context = WindowCatalog.context(at: CGPoint(x: rect.midX, y: rect.midY))
                if self.delay == 0, let frozen, let image = frozen.crop(rect) {
                    self.busy = false
                    use(image, rect, context)
                    return
                }
                self.afterDelay(showing: rect, cancelled: cancelled) {
                    Task { @MainActor in
                        let image = await ScreenGrabber.capture(rect: rect, on: screen)
                        self.busy = false
                        guard let image else { NSSound.beep(); cancelled?(); return }
                        use(image, rect, context)
                    }
                }
            case .window(let window):
                var context = ScreenshotSettings.NameContext()
                context.app = window.owner
                context.window = window.title.isEmpty ? nil : window.title
                self.afterDelay(showing: window.frame, cancelled: cancelled) {
                    Task { @MainActor in
                        let image = await ScreenGrabber.capture(windowID: window.id)
                        self.busy = false
                        guard let image else { NSSound.beep(); cancelled?(); return }
                        use(image, window.frame, context)
                    }
                }
            }
        }
        return true
    }

    private func afterDelay(showing rect: CGRect?, cancelled: (@MainActor () -> Void)? = nil, _ work: @escaping @MainActor () -> Void) {
        let seconds = delay
        guard seconds > 0 else { work(); return }
        let hud = CountdownHUD(area: rect)
        countdown = hud
        hud.run(seconds: seconds) { [weak self] completed in
            self?.countdown = nil
            if completed { work() } else { self?.busy = false; cancelled?() }
        }
    }

    private func finishCapture(_ image: NSImage?, from rect: CGRect, context: ScreenshotSettings.NameContext) {
        busy = false
        guard let image else {
            NSSound.beep()
            return
        }
        deliver(image, from: rect, context: context)
    }

    // MARK: After the capture

    /// The card shows at once; the file is written and the clipboard filled behind it.
    func deliver(_ image: NSImage, from rect: CGRect?, context: ScreenshotSettings.NameContext) {
        let shot = ShotItem(image: image, context: context)
        if ScreenshotSettings.playSound { Self.shutter?.stop(); Self.shutter?.play() }
        if let rect { CaptureFlash.show(rect) }
        lastShot = shot
        if ScreenshotSettings.showQuickAccess {
            QuickAccessController.shared.show(shot, from: rect)
        }
        if ScreenshotSettings.copyToClipboard { Self.copy(image) }
        if ScreenshotSettings.autoSave { saveInBackground(shot) }
    }

    /// After an edit is saved, the clipboard follows when "copy" is on.
    static func copyIfWanted(_ image: NSImage) {
        if ScreenshotSettings.copyToClipboard { copy(image) }
    }

    /// Puts the picture on the clipboard as a promise: it is only encoded when an app actually pastes it.
    static func copy(_ image: NSImage, to pasteboard: NSPasteboard = .general) {
        guard let cg = image.bestCGImage else { return }
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        let provider = LazyImageProvider(image: cg)
        LazyImageProvider.current = provider
        item.setDataProvider(provider, forTypes: [.png, .tiff])
        pasteboard.writeObjects([item])
    }

    /// Saves the shot's picture without holding up the screen, then fills in its file.
    func saveInBackground(_ shot: ShotItem, done: (@MainActor (URL?) -> Void)? = nil) {
        guard let cg = shot.image.bestCGImage else { done?(nil); return }
        shot.isSaving = true
        let destination = Self.destination(for: shot.context)
        Task.detached(priority: .userInitiated) {
            let url = Self.write(cg, to: destination)
            await MainActor.run {
                shot.isSaving = false
                if let url {
                    shot.fileURL = url
                    ScreenshotService.shared.remember(url)
                }
                done?(url)
            }
        }
    }

    /// Writes the picture into the screenshots folder under a fresh name, right away.
    @discardableResult
    func save(_ image: NSImage, context: ScreenshotSettings.NameContext = .init()) -> URL? {
        guard let cg = image.bestCGImage, let url = Self.write(cg, to: Self.destination(for: context)) else { return nil }
        remember(url)
        return url
    }

    /// The folder (per app when that is on), the format and the name for a new file.
    private static func destination(for context: ScreenshotSettings.NameContext) -> (folder: URL, name: String, format: ScreenshotSettings.Format) {
        var folder = ScreenshotSettings.folder
        if ScreenshotSettings.appFolders {
            let app = ScreenshotSettings.sanitized(context.app ?? "")
            folder = folder.appendingPathComponent(app.isEmpty ? "Other" : app, isDirectory: true)
        }
        let format = ScreenshotSettings.format
        return (folder, ScreenshotSettings.newFileName(format: format, context: context), format)
    }

    nonisolated private static func write(_ image: CGImage, to destination: (folder: URL, name: String, format: ScreenshotSettings.Format)) -> URL? {
        guard let data = ScreenshotSettings.encode(image, as: destination.format) else { return nil }
        do {
            try FileManager.default.createDirectory(at: destination.folder, withIntermediateDirectories: true)
            let url = ScreenshotSettings.uniqueURL(in: destination.folder, name: destination.name)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            NSLog("Screenshot save failed: %@", error.localizedDescription)
            return nil
        }
    }

    /// Replaces an existing file with an edited picture (same format as the file).
    func overwrite(_ url: URL, with image: NSImage) -> Bool {
        let format = ScreenshotSettings.Format(fileExtension: url.pathExtension) ?? .png
        guard let data = ScreenshotSettings.encode(image, as: format) else { return false }
        do { try data.write(to: url, options: .atomic); return true } catch { return false }
    }

    func remember(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(200)), forKey: Self.recentKey)
        CaptureHistory.shared.didSave(url)
    }

    func forget(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        paths.removeAll { $0 == url.path }
        UserDefaults.standard.set(paths, forKey: Self.recentKey)
    }

    /// Loaded once instead of being read from disk on every capture.
    private static let shutter: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Pop")
    }()

    // MARK: Temporary files

    /// A private folder for files made only to be dragged or shared; emptied when the app starts and as cards close.
    static let scratchFolder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceCaptures", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }()

    /// A temporary file of the picture, for dragging out or sharing an unsaved shot.
    static func temporaryFile(for shot: ShotItem) -> URL? {
        guard let cg = shot.image.bestCGImage, let data = ScreenshotSettings.encode(cg, as: ScreenshotSettings.format) else { return nil }
        let folder = scratchFolder.appendingPathComponent(shot.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(ScreenshotSettings.newFileName(context: shot.context))
        return (try? data.write(to: url)) != nil ? url : nil
    }

    static func removeTemporaryFiles(for shot: ShotItem) {
        try? FileManager.default.removeItem(at: scratchFolder.appendingPathComponent(shot.id.uuidString, isDirectory: true))
    }
}

/// Encodes the copied picture only when another app asks for it.
final class LazyImageProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    /// The pasteboard doesn't keep its provider alive, so the latest one is held here until it is done.
    @MainActor static var current: LazyImageProvider?
    let image: CGImage

    init(image: CGImage) { self.image = image }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .png, let data = ScreenshotSettings.encode(image, as: .png) {
            item.setData(data, forType: .png)
        } else if type == .tiff {
            let data = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                if CGImageDestinationFinalize(destination) { item.setData(data as Data, forType: .tiff) }
            }
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        MainActor.assumeIsolated { if LazyImageProvider.current === self { LazyImageProvider.current = nil } }
    }
}

// MARK: - Countdown

/// The countdown before a delayed capture: the chosen area stays outlined and a number counts down in it.
/// Esc cancels.
@MainActor
private final class CountdownHUD {
    private let panel: KeyPanel
    private var outline: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var remaining = 0
    private var timer: Timer?
    private var done: ((Bool) -> Void)?
    private var keys: UUID?

    init(area: CGRect?) {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 112, height: 112), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let box = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        box.layer?.cornerRadius = 28
        label.font = .systemFont(ofSize: 46, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 34, width: 112, height: 56)
        box.addSubview(label)
        let hint = NSTextField(labelWithString: "Esc to cancel")
        hint.font = .systemFont(ofSize: 10, weight: .medium)
        hint.textColor = .white.withAlphaComponent(0.6)
        hint.alignment = .center
        hint.frame = NSRect(x: 0, y: 14, width: 112, height: 14)
        box.addSubview(hint)
        panel.contentView = box
        panel.onKey = { [weak self] event in if event.keyCode == 53 { self?.finish(false) } }
        keys = CaptureKeys.shared.push { [weak self] event in
            guard event.keyCode == 53 else { return false }
            self?.finish(false)
            return true
        }

        let screen = area.flatMap { ScreenGrabber.screen(containing: CGPoint(x: $0.midX, y: $0.midY)) } ?? NSScreen.main
        if let area, let screen, area != screen.frame {
            let outline = NSPanel(contentRect: area.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            outline.identifier = ScreenGrabber.chromeIdentifier
            outline.level = .screenSaver
            outline.isOpaque = false
            outline.backgroundColor = .clear
            outline.ignoresMouseEvents = true
            outline.hasShadow = false
            let view = NSView()
            view.wantsLayer = true
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
            view.layer?.borderWidth = 1.5
            outline.contentView = view
            self.outline = outline
        }
        let center = area.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: screen?.frame.midX ?? 0, y: screen?.frame.midY ?? 0)
        panel.setFrameOrigin(NSPoint(x: center.x - 56, y: center.y - 56))
    }

    func run(seconds: Int, done: @escaping (Bool) -> Void) {
        self.done = done
        remaining = seconds
        label.stringValue = "\(remaining)"
        outline?.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.remaining -= 1
                if self.remaining <= 0 { self.finish(true) } else { self.label.stringValue = "\(self.remaining)" }
            }
        }
    }

    private func finish(_ completed: Bool) {
        guard let done else { return }
        self.done = nil
        CaptureKeys.shared.remove(keys)
        timer?.invalidate()
        panel.orderOut(nil)
        outline?.orderOut(nil)
        // The countdown's windows are left out of captures, so the picture can be taken straight away.
        done(completed)
    }
}

/// A borderless panel that can take keys without activating the app, and hands them to a closure.
final class KeyPanel: NSPanel {
    var onKey: ((NSEvent) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) { if let onKey { onKey(event) } else { super.keyDown(with: event) } }
}

// MARK: - Flash and toast

/// A brief white flash over the area just captured, so it is clear what was taken.
@MainActor
enum CaptureFlash {
    static func show(_ rect: CGRect) {
        guard rect.width > 2, rect.height > 2 else { return }
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        panel.contentView = view
        panel.alphaValue = 0.45
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
    }
}

/// A short message near the bottom of the screen with the pointer, for actions that have no card.
@MainActor
enum CaptureToast {
    private static var panel: NSPanel?
    private static var hide: DispatchWorkItem?

    static func show(_ text: String, symbol: String) {
        panel?.orderOut(nil)
        hide?.cancel()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        let width = label.frame.width + 56, height: CGFloat = 38
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        box.layer?.cornerRadius = height / 2
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        box.layer?.borderWidth = 1
        icon.frame = NSRect(x: 14, y: 10, width: 18, height: 18)
        label.frame.origin = NSPoint(x: 40, y: (height - label.frame.height) / 2)
        box.addSubview(icon)
        box.addSubview(label)
        panel.contentView = box
        panel.setAccessibilityLabel(text)
        let screen = ScreenGrabber.screen(containing: NSEvent.mouseLocation) ?? NSScreen.main
        let area = screen?.dockClearFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: area.midX - width / 2, y: area.minY + 40))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        self.panel = panel
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 },
                                                     completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
            }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }
}
