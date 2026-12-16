import AppKit
import Observation

/// What one slot in the dock shows.
struct FDTile: Identifiable, Equatable {
    enum Kind: Equatable { case app, folder, file, link, separator, spacer, trash, profile, stack, openApps, minWindow, group }
    var id: String
    var kind: Kind
    var item: FDItem?
    var pinned: Bool
    var running: NSRunningApplication?
    var name: String
    var path: String?
    var stackID: UUID? = nil
    var windowID: UInt32? = nil

    /// Cheap on purpose: SwiftUI compares tiles on every pointer frame. The running app is usually the very same object,
    /// so its pid is only asked for when it isn't.
    static func == (l: FDTile, r: FDTile) -> Bool {
        l.kind == r.kind && l.pinned == r.pinned && l.id == r.id && l.name == r.name
            && (l.running === r.running || l.running?.processIdentifier == r.running?.processIdentifier)
    }
}

/// Running apps, kept up to date from workspace notifications. Idle cost is zero: nothing polls.
@MainActor
@Observable
final class FDApps {
    static let shared = FDApps()

    private(set) var running: [NSRunningApplication] = []
    private(set) var frontmostPID: pid_t = 0
    private(set) var hiddenPIDs: Set<pid_t> = []
    private(set) var launching: Set<String> = []
    /// Bumped on every change so views refresh.
    private(set) var revision = 0
    @ObservationIgnored private var lastUsed: [pid_t: Date] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]
    @ObservationIgnored private(set) var trashFull = false
    @ObservationIgnored private var trashSource: DispatchSourceFileSystemObject?
    var onChange: (() -> Void)?
    private(set) var downloading = false
    @ObservationIgnored private var dlSource: DispatchSourceFileSystemObject?

    func watchDownloads() {
        guard dlSource == nil else { return }
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        func check() {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let now = names.contains { $0.hasSuffix(".crdownload") || $0.hasSuffix(".download") || $0.hasSuffix(".part") }
            if now != downloading { downloading = now; revision &+= 1; onChange?() }
        }
        check()
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { check() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        dlSource = src
    }

    func start() {
        guard observers.isEmpty else { return }
        refresh()
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = name == NSWorkspace.didActivateApplicationNotification ? app?.processIdentifier : nil
                MainActor.assumeIsolated {
                    if let pid { self?.lastUsed[pid] = Date() }
                    self?.refresh()
                    if app?.bundleIdentifier == "com.apple.finder" { self?.updateTrashState() }
                }
            })
        }
        watchTrash()
    }

    func stop() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.forEach { nc.removeObserver($0) }
        observers = []
        trashSource?.cancel()
        trashSource = nil
        dlSource?.cancel()
        dlSource = nil
        downloading = false
        iconCache.removeAll()
    }

    func refresh() {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        running = apps
        frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        hiddenPIDs = Set(apps.filter(\.isHidden).map(\.processIdentifier))
        launching = launching.filter { id in !apps.contains { $0.bundleIdentifier == id } }
        revision &+= 1
        onChange?()
    }

    func runningApp(bundleID: String?, path: String?) -> NSRunningApplication? {
        if let bundleID, let app = running.first(where: { $0.bundleIdentifier == bundleID }) { return app }
        if let path { return running.first { $0.bundleURL?.path == path } }
        return nil
    }

    /// Unpinned running apps in the profile's order.
    func unpinned(for profile: FDProfile) -> [NSRunningApplication] {
        let pinnedIDs = Set(profile.items.compactMap(\.bundleID))
        let pinnedPaths = Set(profile.items.compactMap(\.path))
        let apps = running.filter { app in
            if let id = app.bundleIdentifier, pinnedIDs.contains(id) { return false }
            if let p = app.bundleURL?.path, pinnedPaths.contains(p) { return false }
            return true
        }
        switch profile.runningOrder {
        case .processStart: return apps.sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
        case .alphabetical: return apps.sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        case .lastUsed: return apps.sorted { (lastUsed[$0.processIdentifier] ?? .distantPast) > (lastUsed[$1.processIdentifier] ?? .distantPast) }
        }
    }

    // MARK: Icons

    func icon(for tile: FDTile) -> NSImage {
        let day = Calendar.current.component(.day, from: Date())
        let live = FDStore.shared.s.liveAppIcons && (tile.item?.bundleID == "com.apple.iCal" || tile.running?.bundleIdentifier == "com.apple.iCal")
        let key = (tile.running?.bundleURL?.path ?? tile.path ?? tile.id) + (live ? "#\(day)" : "")
        if tile.kind == .trash { return trashIcon() }
        if let cached = iconCache[key] { return cached }
        let image: NSImage
        if let app = tile.running, let icon = app.icon { image = icon }
        else if let path = tile.path { image = NSWorkspace.shared.icon(forFile: path) }
        else { image = NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: nil) ?? NSImage() }
        image.size = NSSize(width: 128, height: 128)
        if live {
            let out = NSImage(size: NSSize(width: 128, height: 128))
            out.lockFocus()
            image.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
            let text = "\(day)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 62, weight: .light), .foregroundColor: NSColor.black]
            let sz = text.size(withAttributes: attrs)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 26, y: 20, width: 76, height: 66), xRadius: 6, yRadius: 6).fill()
            text.draw(at: NSPoint(x: 64 - sz.width / 2, y: 53 - sz.height / 2), withAttributes: attrs)
            out.unlockFocus()
            iconCache[key] = out
            return out
        }
        iconCache[key] = image
        return image
    }

    func trashIcon() -> NSImage {
        let key = trashFull ? "trash.full" : "trash.empty"
        if let cached = iconCache[key] { return cached }
        let custom = trashFull ? FDStore.shared.s.trashFullIcon : FDStore.shared.s.trashEmptyIcon
        if !custom.isEmpty, let img = NSImage(contentsOfFile: custom) { iconCache[key] = img; return img }
        let name = trashFull ? "TrashIcon-Full" : "TrashIcon"
        let path = "/System/Library/CoreServices/Dock.app/Contents/Resources/trash\(trashFull ? "full" : "empty")2.png"
        let image = NSImage(contentsOfFile: path) ?? NSImage(systemSymbolName: trashFull ? "trash.fill" : "trash", accessibilityDescription: name) ?? NSImage()
        iconCache[key] = image
        return image
    }

    func dropIcons() { iconCache.removeAll() }

    // MARK: Trash

    private var trashURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash") }

    private func watchTrash() {
        updateTrashState()
        let fd = Darwin.open(trashURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.updateTrashState() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        trashSource = source
    }

    private(set) var trashAccess = true
    @ObservationIgnored private var finderPoll: Timer?

    func updateTrashState() {
        do {
            let items = try FileManager.default.contentsOfDirectory(atPath: trashURL.path).filter { $0 != ".DS_Store" && !$0.hasPrefix(".") }
            trashAccess = true
            finderPoll?.invalidate(); finderPoll = nil
            setTrashFull(!items.isEmpty)
        } catch {
            // macOS keeps ~/.Trash behind a permission. Fall back to asking Finder when the user allows it.
            trashAccess = false
            guard FDStore.shared.s.trashAskFinder else { return }
            askFinder()
            if finderPoll == nil {
                let t = Timer(timeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { FDApps.shared.askFinder() } }
                t.tolerance = 2
                RunLoop.main.add(t, forMode: .common)
                finderPoll = t
            }
        }
    }

    private func setTrashFull(_ full: Bool) {
        if full != trashFull { trashFull = full; revision &+= 1; onChange?() }
    }

    func askFinder() {
        DispatchQueue.global(qos: .utility).async {
            var err: NSDictionary?
            let r = NSAppleScript(source: "tell application \"Finder\" to count items of trash")?.executeAndReturnError(&err)
            let n = r?.int32Value ?? 0
            DispatchQueue.main.async { MainActor.assumeIsolated { FDApps.shared.setTrashFull(n > 0) } }
        }
    }

    func emptyTrash() {
        DispatchQueue.global(qos: .userInitiated).async {
            // Built on the queue that runs it: NSAppleScript is not Sendable.
            var err: NSDictionary?
            _ = NSAppleScript(source: "tell application \"Finder\" to empty the trash")?.executeAndReturnError(&err)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { FDApps.shared.updateTrashState() } }
        }
    }

    // MARK: Actions

    func open(_ tile: FDTile) {
        switch tile.kind {
        case .app:
            if let app = tile.running {
                if app.isHidden { app.unhide() }
                app.activate(options: [.activateAllWindows])
            } else if let path = tile.path {
                let id = tile.item?.bundleID ?? path
                launching.insert(id)
                revision &+= 1
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { FDApps.shared.refresh() } }
                }
            }
        case .folder, .file:
            if let path = tile.path { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        case .link:
            if let s = tile.item?.url, let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .trash:
            NSWorkspace.shared.open(trashURL)
        default: break
        }
    }
}

extension NSRunningApplication {
    /// Hides the app, or shows it again if it is hidden.
    @discardableResult func toggleHidden() -> Bool { isHidden ? unhide() : hide() }
}
