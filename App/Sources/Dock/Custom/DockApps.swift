import AppKit
import ApplicationServices
import Observation

/// What the dock needs to know about apps: which are running, which is in front, their icons and their badges.
@MainActor
@Observable
final class DockAppsModel {
    static let shared = DockAppsModel()

    struct Running: Equatable, Identifiable {
        let bundleID: String
        let name: String
        let path: String
        var id: String { bundleID }
    }

    /// Apps with a Dock presence that are running now, in the order they were launched.
    private(set) var running: [Running] = []
    private(set) var frontmost: String?
    /// App name → the badge the macOS Dock shows for it ("3", "•").
    private(set) var badges: [String: String] = [:]
    /// Apps the dock has asked to open that aren't up yet; their tiles bounce.
    private(set) var launching: Set<String> = []
    /// App name → how many times its badge has risen or changed; a tile hops when its count moves.
    private(set) var attention: [String: Int] = [:]
    @ObservationIgnored private var badgesPrimed = false
    private(set) var trashHasItems = false
    /// How many things the Trash holds, as far as the folder's link count says.
    private(set) var trashCount = 0
    /// Bumped when a drop lands (the tile bounces) and when one fails (the tile shakes).
    private(set) var trashPulse = 0
    private(set) var trashShake = 0
    @ObservationIgnored private var trashTimer: Timer?
    @ObservationIgnored private var trashWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var badgeTimer: Timer?
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored var wantsBadges = false

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
        let timer = Timer(timeInterval: 6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.slowRefresh() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        badgeTimer = timer
        slowRefresh()
        // The Trash follows Finder through a watch on its folder; if the folder can't be opened, a slow `stat` stands in.
        refreshTrash()
        let trashPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        let fd = Darwin.open(trashPath, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .link, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refreshTrash() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            trashWatcher = source
        } else {
            let trash = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTrash() }
            }
            trash.tolerance = 1.5
            RunLoop.main.add(trash, forMode: .common)
            trashTimer = trash
        }
    }

    /// Memory used by cached application icons. Every cached icon is one fixed-size bitmap, so this is a count,
    /// not a walk over image data.
    var memoryFootprint: UInt64 { UInt64(icons.count) * UInt64(Self.iconPixels * Self.iconPixels * 4) }

    /// Icons are drawn from one bitmap each, big enough for the largest tile magnified on a Retina display. The
    /// system's own icon carries every size from 16 to 1024 points, and holding those would cost tens of MB.
    private static let iconPixels = 224

    private static func flattened(_ source: NSImage) -> NSImage {
        let points = CGFloat(iconPixels / 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: iconPixels, pixelsHigh: iconPixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return source }
        rep.size = NSSize(width: points, height: points)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return source }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: points, height: points), from: .zero, operation: .copy, fraction: 1)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    func stop() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        badgeTimer?.invalidate()
        badgeTimer = nil
        trashTimer?.invalidate()
        trashTimer = nil
        trashWatcher?.cancel()
        trashWatcher = nil
        icons.removeAll()
        names.removeAll()
    }

    private func refresh() {
        FeatureMeter.shared.time(.fluenceDock) {
            let apps = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
                .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
            var seen = Set<String>()
            let list = apps.compactMap { app -> Running? in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return Running(bundleID: id, name: app.localizedName ?? id, path: app.bundleURL?.path ?? "")
            }
            if list != running { running = list }
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if front != frontmost { frontmost = front }
            settleLaunching(apps)
        }
    }

    /// An app stops bouncing once it has finished opening.
    private func settleLaunching(_ apps: [NSRunningApplication]? = nil) {
        guard !launching.isEmpty else { return }
        let up = Set((apps ?? NSWorkspace.shared.runningApplications).filter(\.isFinishedLaunching).compactMap(\.bundleIdentifier))
        let remaining = launching.subtracting(up)
        if remaining != launching { launching = remaining }
    }

    private func slowRefresh() {
        guard !DockMenuTracking.active else { return }
        FeatureMeter.shared.time(.fluenceDock) {
            settleLaunching()
            let fresh = wantsBadges ? Self.readBadges() : [:]
            if fresh != badges {
                // A badge that appeared or changed on an app that isn't in front asks for attention.
                if badgesPrimed {
                    let front = frontmost.map { name(forBundleID: $0) }
                    for (app, text) in fresh where badges[app] != text && app != front {
                        attention[app, default: 0] += 1
                    }
                }
                badges = fresh
            }
            if wantsBadges { badgesPrimed = true }
        }
    }

    /// The Trash folder is protected: listing it fails without Full Disk Access, which is why an app that tries
    /// always sees an empty one. Its metadata is not protected, and on APFS a folder's link count is its number
    /// of entries plus two.
    func refreshTrash() {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        var count = max(0, Int(info.st_nlink) - 2)
        // Finder leaves a `.DS_Store` behind; on its own it isn't something in the Trash.
        if count == 1 {
            var hidden = stat()
            if stat(path + "/.DS_Store", &hidden) == 0 { count = 0 }
        }
        if count != trashCount { trashCount = count }
        let full = count > 0
        if full != trashHasItems { trashHasItems = full }
    }

    /// The macOS Dock exposes each icon's badge to accessibility, and keeps doing so while it is hidden.
    private static func readBadges() -> [String: String] {
        guard AXIsProcessTrusted(),
              let dock = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else { return [:] }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        func string(_ element: AXUIElement, _ attribute: String) -> String? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return value as? String
        }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var result: [String: String] = [:]
        for list in children(root) where string(list, kAXRoleAttribute as String) == "AXList" {
            for item in children(list).prefix(200) {
                // Most icons have no badge, so the label is asked first and the title only when there is one.
                guard let label = string(item, "AXStatusLabel"), !label.isEmpty,
                      let title = string(item, kAXTitleAttribute as String), !title.isEmpty else { continue }
                // A badge is a count or a short word; a bundle id (some apps leak one) isn't one.
                if label.contains("."), label.contains(where: \.isLetter) { continue }
                result[title] = String(label.prefix(6))
            }
        }
        return result
    }

    // MARK: Looking apps up

    func isRunning(_ bundleID: String) -> Bool { running.contains { $0.bundleID == bundleID } }

    func url(for item: DockItem) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.ref) { return url }
        return !item.path.isEmpty && FileManager.default.fileExists(atPath: item.path) ? URL(fileURLWithPath: item.path) : nil
    }

    func name(for item: DockItem) -> String {
        if let live = running.first(where: { $0.bundleID == item.ref }) { return live.name }
        if let cached = names[item.ref] { return cached }
        let name = url(for: item).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? item.ref.split(separator: ".").last.map(String.init) ?? item.ref
        names[item.ref] = name
        return name
    }

    func icon(for item: DockItem) -> NSImage {
        if let cached = icons[item.ref] { return cached }
        guard let url = url(for: item) else {
            return NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        let image = Self.flattened(NSWorkspace.shared.icon(forFile: url.path))
        icons[item.ref] = image
        return image
    }

    /// A file or folder's icon, drawn once into one sharp bitmap and kept. Asking the system for it on every redraw gave a
    /// fresh, lower-resolution image each time, which looked soft and flickered as the pointer crossed the tile.
    func fileIcon(path: String) -> NSImage {
        let key = "file:" + path
        if let cached = icons[key] { return cached }
        let image = Self.flattened(NSWorkspace.shared.icon(forFile: path))
        icons[key] = image
        return image
    }

    func badge(for item: DockItem) -> String? { badges[name(for: item)] }

    func attention(for item: DockItem) -> Int { attention[name(for: item)] ?? 0 }

    private func name(forBundleID id: String) -> String { running.first { $0.bundleID == id }?.name ?? id }

    // MARK: Acting on apps

    /// A click on an app tile: open it, bring it forward, or (when asked) hide it if it is already in front.
    func activate(_ item: DockItem, hideIfFront: Bool) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.ref).first {
            if hideIfFront, app.isActive, item.ref != "com.apple.finder" {
                app.hide()
            } else {
                app.unhide()
                app.activate(options: [.activateAllWindows])
                // An app with no windows open gets its "reopen" event, as a Dock click gives it.
                if let url = url(for: item) { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
            }
            return
        }
        guard let url = url(for: item) else { NSSound.beep(); return }
        // The tile bounces until the app is up; a launch that never finishes stops bouncing after a while.
        launching.insert(item.ref)
        let id = item.ref
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.launching.remove(id) }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error != nil { DispatchQueue.main.async { self?.launching.remove(id) } }
        }
    }

    func open(_ files: [URL], with item: DockItem) {
        guard let url = url(for: item) else { NSSound.beep(); return }
        NSWorkspace.shared.open(files, withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func quit(_ bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }

    func hide(_ bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.hide() }
    }

    func revealInFinder(_ item: DockItem) {
        if let url = url(for: item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Trash

    func openTrash() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
    }

    /// Moves files to the Trash. The tile bounces when something lands and shakes when nothing could be moved.
    func moveToTrash(_ files: [URL]) {
        // The dock's own window and anything already in the Trash are left alone.
        let trashPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        let movable = files.filter { !$0.path.hasPrefix(trashPath + "/") }
        guard !movable.isEmpty else { trashShake &+= 1; return }
        NSWorkspace.shared.recycle(movable) { [weak self] trashed, error in
            if let error { NSLog("Fluence Dock: Trash: %@", error.localizedDescription) }
            let moved = !trashed.isEmpty
            Task { @MainActor in
                guard let self else { return }
                self.refreshTrash()
                if moved { self.trashPulse &+= 1 } else { self.trashShake &+= 1; NSSound.beep() }
                self.slowRefresh()
            }
        }
    }

    /// Asks Finder to empty the Trash; Finder shows its own confirmation. The request runs off the main thread,
    /// since Finder doesn't answer until the confirmation has been dealt with.
    func emptyTrash() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty the trash")?.executeAndReturnError(&error)
            let code = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
            let message = error?[NSAppleScript.errorMessage] as? String
            DispatchQueue.main.async {
                if let error { NSLog("Fluence Dock: Empty Trash: %@", error) }
                // -1743: Automation access to Finder was declined or never granted.
                if code == -1743 || code == -600 {
                    let alert = NSAlert()
                    alert.messageText = "Fluence Launcher can't control Finder"
                    alert.informativeText = "Emptying the Trash is done through Finder. Allow Fluence Launcher under System Settings › Privacy & Security › Automation › Finder, then try again."
                    alert.addButton(withTitle: "Open Settings")
                    alert.addButton(withTitle: "Cancel")
                    NSApp.activate()
                    if alert.runModal() == .alertFirstButtonReturn {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
                    }
                } else if let message, code != 0, code != -128 {
                    NSLog("Fluence Dock: Empty Trash failed (%d): %@", code, message)
                }
                // The icon follows once Finder has emptied the folder.
                for delay in [0.4, 1.2, 3.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.refreshTrash() }
                }
            }
        }
    }
}

/// Hides the macOS Dock by making it auto-hide after a delay so long it never appears, and puts the user's own
/// settings back exactly as they were when switched off.
enum AppleDockHider {
    static let savedKey = "fluenceDockAppleOriginal"
    private static let keys = ["autohide", "autohide-delay"]
    /// Stored for a setting that had no value before, so it can be removed again rather than set.
    private static let absent = "__absent__"

    static func isHidden(defaults: UserDefaults = .standard) -> Bool { defaults.dictionary(forKey: savedKey) != nil }

    /// Returns false when the Dock's settings couldn't be written.
    @discardableResult
    static func hide(domain: String = "com.apple.dock", defaults: UserDefaults = .standard, restartDock: Bool = true) -> Bool {
        guard !isHidden(defaults: defaults) else { return true }
        var original: [String: Any] = [:]
        for key in keys {
            original[key] = CFPreferencesCopyAppValue(key as CFString, domain as CFString) ?? (absent as CFString)
        }
        CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanTrue, domain as CFString)
        CFPreferencesSetAppValue("autohide-delay" as CFString, 1000 as CFNumber, domain as CFString)
        guard CFPreferencesAppSynchronize(domain as CFString) else { return false }
        defaults.set(original, forKey: savedKey)
        if restartDock { restart() }
        return true
    }

    @discardableResult
    static func restore(domain: String = "com.apple.dock", defaults: UserDefaults = .standard, restartDock: Bool = true) -> Bool {
        guard let original = defaults.dictionary(forKey: savedKey) else { return true }
        for key in keys {
            let value = original[key]
            let wasAbsent = value == nil || (value as? String) == absent
            CFPreferencesSetAppValue(key as CFString, wasAbsent ? nil : value as CFPropertyList?, domain as CFString)
        }
        guard CFPreferencesAppSynchronize(domain as CFString) else { return false }
        defaults.removeObject(forKey: savedKey)
        if restartDock { restart() }
        return true
    }

    /// The Dock reads its settings only when it starts; macOS relaunches it at once.
    private static func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        try? process.run()
    }

    /// `--dock-hider-selftest`: runs hide and restore against a scratch settings domain and logs the result.
    static func selfTest() {
        let domain = "com.mcwiseman.FluenceLauncher.dockhider-test"
        let scratch = UserDefaults(suiteName: domain + ".saved")!
        scratch.removeObject(forKey: savedKey)
        func read(_ key: String) -> String { CFPreferencesCopyAppValue(key as CFString, domain as CFString).map { "\($0)" } ?? "nil" }
        CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanFalse, domain as CFString)
        CFPreferencesSetAppValue("autohide-delay" as CFString, nil, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
        let before = "\(read("autohide"))/\(read("autohide-delay"))"
        hide(domain: domain, defaults: scratch, restartDock: false)
        let during = "\(read("autohide"))/\(read("autohide-delay"))"
        restore(domain: domain, defaults: scratch, restartDock: false)
        let after = "\(read("autohide"))/\(read("autohide-delay"))"
        NSLog("dock-hider-selftest: before=%@ during=%@ after=%@ %@", before, during, after, before == after && during == "1/1000" ? "PASS" : "FAIL")
        for key in keys { CFPreferencesSetAppValue(key as CFString, nil, domain as CFString) }
        CFPreferencesAppSynchronize(domain as CFString)
        scratch.removePersistentDomain(forName: domain + ".saved")
    }
}
