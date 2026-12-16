import AppKit
import SwiftUI

// Building the dock's tiles, and reading other apps' windows off the main thread.
extension FDController {
    func rebuildTiles() {
        guard started else { return }
        let interval = FDSignpost.signposter.beginInterval("rebuildTiles")
        defer { FDSignpost.signposter.endInterval("rebuildTiles", interval) }
        let profile = store.active
        model.settings = store.s
        model.profile = profile
        model.activeName = profile.name
        model.trashFull = apps.trashFull
        model.launching = apps.launching
        model.frontPID = apps.frontmostPID
        model.profileIcon = profile.customIconPath.flatMap(cachedImage)
        model.backgroundImage = profile.backgroundImagePath.flatMap(cachedImage)
        if profile.enhancedIndicators { refreshCounts() }
        updateBadgeTimer()

        var tiles: [FDTile] = []
        if store.s.showProfileButton {
            tiles.append(FDTile(id: "profile", kind: .profile, item: nil, pinned: false, running: nil, name: profile.name, path: nil))
        }
        func tile(for item: FDItem) -> FDTile {
            let id = item.id.uuidString
            switch item.kind {
            case .app:
                let run = apps.runningApp(bundleID: item.bundleID, path: item.path)
                return FDTile(id: id, kind: .app, item: item, pinned: true, running: run, name: run?.localizedName ?? item.displayName, path: item.path ?? run?.bundleURL?.path)
            case .folder: return FDTile(id: id, kind: .folder, item: item, pinned: true, running: nil, name: item.displayName, path: item.path)
            case .file: return FDTile(id: id, kind: .file, item: item, pinned: true, running: nil, name: item.displayName, path: item.path)
            case .group: return FDTile(id: id, kind: .group, item: item, pinned: true, running: item.children.compactMap { c in self.apps.runningApp(bundleID: c.bundleID, path: c.path) }.first, name: item.displayName, path: item.children.first?.path)
            case .link: return FDTile(id: id, kind: .link, item: item, pinned: true, running: nil, name: item.displayName, path: nil)
            case .separator: return FDTile(id: id, kind: .separator, item: item, pinned: true, running: nil, name: "", path: nil)
            case .spacer: return FDTile(id: id, kind: .spacer, item: item, pinned: true, running: nil, name: "", path: nil)
            }
        }
        let firstSeparator = profile.items.firstIndex { $0.kind == .separator }
        let head = firstSeparator.map { Array(profile.items[..<$0]) } ?? profile.items
        let tail = firstSeparator.map { Array(profile.items[$0...]) } ?? []
        tiles += head.map(tile(for:))
        var extra = profile.showRunningApps ? apps.unpinned(for: profile) : []
        minimizedWindows = [:]
        // Window counts and Accessibility reads come from the cache that `refreshExtras` fills off the main thread.
        if !profile.windowlessApps || profile.runningCurrentSpaceOnly, !extras.counts.isEmpty {
            let counts = extras.counts
            extra = extra.filter { (counts[$0.processIdentifier] ?? 0) > 0 || (profile.windowlessApps && !profile.runningCurrentSpaceOnly) }
        }
        if profile.ungroupedWindows, AXIsProcessTrusted() {
            var rest: [NSRunningApplication] = []
            for app in extra {
                let wins = extras.windows[app.processIdentifier] ?? []
                if wins.count > 1 {
                    for w in wins {
                        minimizedWindows[UInt32(w.id)] = w
                        tiles.append(FDTile(id: "win-\(w.id)", kind: .minWindow, item: nil, pinned: false, running: app, name: profile.showWindowTitles ? w.title : (app.localizedName ?? ""), path: app.bundleURL?.path, windowID: UInt32(w.id)))
                    }
                } else { rest.append(app) }
            }
            extra = rest
        }
        if profile.stackOpenApps, !extra.isEmpty {
            tiles.append(FDTile(id: "open-apps", kind: .openApps, item: nil, pinned: false, running: nil, name: "Open Apps (\(extra.count))", path: nil))
            extra = []
        }
        if !extra.isEmpty {
            if !head.isEmpty, profile.runningSeparator { tiles.append(FDTile(id: "sep-running", kind: .separator, item: nil, pinned: false, running: nil, name: "", path: nil)) }
            for app in extra {
                tiles.append(FDTile(id: "run-\(app.processIdentifier)", kind: .app, item: nil, pinned: false, running: app, name: app.localizedName ?? "App", path: app.bundleURL?.path))
            }
        }
        tiles += tail.map(tile(for:))
        model.stacks = Dictionary(uniqueKeysWithValues: store.stacks.map { ($0.id, $0) })
        if profile.showMinimizedFromMenuBarApps, AXIsProcessTrusted() {
            for w in extras.minimized {
                guard let app = NSRunningApplication(processIdentifier: w.pid), !app.isTerminated else { continue }
                minimizedWindows[UInt32(w.id)] = w
                tiles.append(FDTile(id: "min-\(w.id)", kind: .minWindow, item: nil, pinned: false, running: app, name: w.title.isEmpty ? (app.localizedName ?? "Window") : w.title, path: app.bundleURL?.path, windowID: UInt32(w.id)))
            }
        }
        if store.s.showWidgets {
            let visible = store.stacks.filter { $0.profileIDs.isEmpty || $0.profileIDs.contains(profile.id) }
            if !visible.isEmpty, !tiles.isEmpty, tiles.last?.kind != .separator { tiles.append(FDTile(id: "sep-widgets", kind: .separator, item: nil, pinned: false, running: nil, name: "", path: nil)) }
            for st in visible { tiles.append(FDTile(id: "stack-\(st.id.uuidString)", kind: .stack, item: nil, pinned: false, running: nil, name: st.name, path: nil, stackID: st.id)) }
        }
        if profile.showTrash {
            if !tiles.isEmpty, tiles.last?.kind != .separator { tiles.append(FDTile(id: "sep-trash", kind: .separator, item: nil, pinned: false, running: nil, name: "", path: nil)) }
            tiles.append(FDTile(id: "trash", kind: .trash, item: nil, pinned: false, running: nil, name: "Trash", path: nil))
        }
        // A separator at either end, or two in a row, draws as stray lines.
        var clean: [FDTile] = []
        for t in tiles {
            if t.kind == .separator, clean.isEmpty || clean.last?.kind == .separator { continue }
            clean.append(t)
        }
        if clean.last?.kind == .separator { clean.removeLast() }
        // Names from AppKit arrive as bridged NSStrings, which compare slowly; make them native Swift strings once.
        for i in clean.indices { clean[i].id.makeContiguousUTF8(); clean[i].name.makeContiguousUTF8() }
        if clean != model.tiles { model.tiles = clean }
        refreshExtras(for: profile)
        // Only a pinned Downloads folder needs the download watcher (and the folder access it implies).
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
        if clean.contains(where: { $0.kind == .folder && $0.path == downloads }) { apps.watchDownloads() }
        if store.s.keepIconsIdeal { model.fit = 1 } else {
            model.fit = 1
            let avail = (store.s.edge.vertical ? (screen?.frame.height ?? 1000) : (screen?.frame.width ?? 1600)) - CGFloat(store.s.screenMargin) * 2 - 24 - model.maxGrowth
            let need = model.baseBarLength
            if need > avail, avail > 100 { model.fit = max(0.35, avail / need) }
        }
        relayout()
    }

    func refreshExtras(for profile: FDProfile) {
        let needCounts = !profile.windowlessApps || profile.runningCurrentSpaceOnly
        let trusted = AXIsProcessTrusted()
        let needWindows = profile.ungroupedWindows && trusted
        let needMinimized = profile.showMinimizedFromMenuBarApps && trusted
        guard needCounts || needWindows || needMinimized, extrasTask == nil, Date().timeIntervalSince(extrasAt) > 1.0 else { return }
        extrasAt = Date()
        let s = store.s
        let onScreen = profile.runningCurrentSpaceOnly
        let windowContexts = needWindows ? apps.unpinned(for: profile).map { FDWindowService.context(for: $0, settings: s) } : []
        var minimizedSettings = s
        minimizedSettings.windowsIncludeHidden = true; minimizedSettings.windowsCurrentSpaceOnly = false; minimizedSettings.windowsCurrentMonitorOnly = false
        let minimizedContexts: [FDWindowService.ReadContext] = needMinimized
            ? NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.processIdentifier != getpid()
                    && ($0.activationPolicy == .accessory || (profile.includeDockedMinimized && $0.activationPolicy == .regular))
            }.map { FDWindowService.context(for: $0, settings: minimizedSettings) }
            : []
        extrasTask = Task.detached(priority: .utility) {
            var result = WindowExtras()
            if needCounts { result.counts = FDSystem.windowCounts(onScreenOnly: onScreen) }
            for c in windowContexts { result.windows[c.pid] = FDWindowService.readWindows(c) }
            for c in minimizedContexts { result.minimized += FDWindowService.readWindows(c).filter(\.minimized) }
            await MainActor.run { FDController.shared.applyExtras(result) }
        }
    }

    func applyExtras(_ result: WindowExtras) {
        extrasTask = nil
        guard result.signature != extras.signature else { return }
        extras = result
        rebuildTiles()
    }

    /// Window counts for the indicator dots, read off the main thread and at most every few seconds.
    func refreshCounts() {
        guard Date().timeIntervalSince(countsAt) > 3 else { return }
        countsAt = Date()
        let onScreen = store.active.countCurrentSpaceOnly
        Task.detached(priority: .utility) {
            let counts = FDSystem.windowCounts(onScreenOnly: onScreen)
            await MainActor.run { FDController.shared.model.counts = counts }
        }
    }

    func cachedImage(_ path: String) -> NSImage? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        if let hit = imageCache[path], hit.modified == modified { return hit.image }
        guard let image = NSImage(contentsOfFile: path) else { imageCache[path] = nil; return nil }
        imageCache[path] = (modified, image)
        return image
    }
}
