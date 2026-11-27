import AppKit
import SwiftUI

// Hover panels, clicks, icon gestures and actions.
extension FDController {
    func updateHover() {
        FDSignpost.signposter.emitEvent("hover")
        let s = store.s
        if model.shelfOpen || model.frozen { hoverIntent.cancel(); if FDController.shared.features.previews.isOpen { FDController.shared.features.previews.hide() }; return }
        guard s.previewsEnabled, s.openPanelsWith == .hover else { return }
        let previews = FDController.shared.features.previews
        let hoveredNow = tileAtPointer()
        if s.hoverHaptics, hoveredNow?.id != lastHoverID, hoveredNow != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        lastHoverID = hoveredNow?.id

        var target: FDHoverTarget?
        if let t = hoveredNow, t.kind == .app, let app = t.running, !excluded(app) { target = .preview(t.id) }
        hoverIntent.update(
            target: target,
            isOpen: previews.isOpen,
            isCurrent: { t in
                switch t {
                case .preview(let tileID): return previews.isOpen && previews.currentPID == self.model.tiles.first(where: { $0.id == tileID })?.running?.processIdentifier
                }
            },
            openDelay: s.instantHover ? 0 : s.previewDelay,
            closeGrace: s.panelHideDelay,
            open: { [weak self] t in
                guard let self, case .preview(let tileID) = t, let tile = self.model.tiles.first(where: { $0.id == tileID }) else { return }
                self.showPreviews(for: tile)
            },
            close: { if previews.isOpen { previews.hide() } })
    }

    func middleClick() {
        guard let tile = tileAtPointer(), tile.kind == .app else { return }
        switch store.s.middleClick {
        case .none: break
        case .launchNew:
            if let path = tile.path {
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
            }
        case .quit: tile.running?.terminate()
        case .hide: tile.running?.toggleHidden()
        }
    }

    func activate(_ tile: FDTile) {
        holdTask?.cancel()
        if suppressClick { suppressClick = false; return }
        let s = store.s
        if tile.kind == .trash {
            if s.trashClickMenu, let rect = tileRect(tile) {
                let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                let items = ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).filter { $0 != ".DS_Store" }.prefix(10)
                var entries = items.map { name in FDMenuEntry(title: name) { NSWorkspace.shared.activateFileViewerSelecting([trash.appendingPathComponent(name)]) } }
                if !entries.isEmpty { entries.append(FDMenuEntry(title: "", divider: true)) }
                entries.append(FDMenuEntry(title: "Open Trash") { NSWorkspace.shared.open(trash) })
                entries.append(FDMenuEntry(title: "Empty Trash", disabled: !apps.trashFull) { FDController.shared.requestEmptyTrash() })
                FDController.shared.features.cardMenu.show(entries, at: NSPoint(x: rect.midX, y: rect.maxY))
            } else { apps.open(tile) }
            return
        }
        if tile.kind == .group, let item = tile.item, let rect = tileRect(tile) {
            var kids = item.children
            if store.active.groupOpenFirst { kids.sort { (apps.runningApp(bundleID: $0.bundleID, path: $0.path) != nil ? 0 : 1) < (apps.runningApp(bundleID: $1.bundleID, path: $1.path) != nil ? 0 : 1) } }
            let entries = kids.map { c in FDMenuEntry(title: c.displayName) {
                if let app = FDApps.shared.runningApp(bundleID: c.bundleID, path: c.path) { app.unhide(); app.activate(options: [.activateAllWindows]) }
                else if let p = c.path { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: NSWorkspace.OpenConfiguration()) }
            } }
            FDController.shared.features.cardMenu.show(entries, at: NSPoint(x: rect.midX, y: rect.maxY))
            return
        }
        if tile.kind == .openApps, let rect = tileRect(tile) {
            let entries = apps.unpinned(for: store.active).map { app in FDMenuEntry(title: app.localizedName ?? "App") { app.unhide(); app.activate(options: [.activateAllWindows]) } }
            FDController.shared.features.cardMenu.show(entries, at: NSPoint(x: rect.midX, y: rect.maxY))
            return
        }
        if tile.kind == .minWindow, let wid = tile.windowID, let w = minimizedWindows[wid] { FDWindowService.raise(w); return }
        if tile.kind == .folder, s.openFoldersWith == .popup || store.active.expandFolders, let path = tile.path, let rect = tileRect(tile) {
            FDController.shared.features.folderPopup.show(path: path, anchor: rect)
            return
        }
        if tile.kind == .app, let app = tile.running {
            if s.previewsEnabled, s.openPanelsWith == .optionClick, NSEvent.modifierFlags.contains(.option) {
                showPreviews(for: tile)
                return
            }
            if app.processIdentifier == apps.frontmostPID {
                switch s.clickActive {
                case .none: break
                case .hide: app.hide(); return
                case .minimizeAll:
                    for w in FDWindowService.windows(for: app, settings: s) where !w.minimized { FDWindowService.toggleMinimize(w) }
                    return
                case .cycleWindows:
                    let wins = FDWindowService.windows(for: app, settings: s)
                    if wins.count > 1, let last = wins.last { FDWindowService.raise(last); return }
                }
            }
        }
        FDController.shared.features.previews.hide()
        if s.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        apps.open(tile)
    }

    func requestRemove(_ tile: FDTile) {
        if store.s.confirmRemove {
            let alert = NSAlert()
            alert.messageText = "Remove “\(tile.name)” from the dock?"
            alert.informativeText = "The item itself isn't deleted."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        FDActions.unpin(tile)
    }

    func requestEmptyTrash() {
        if store.s.confirmEmptyTrash {
            let alert = NSAlert()
            alert.messageText = "Empty the Trash?"
            alert.informativeText = "Items in the Trash are deleted permanently. This can't be undone."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Empty Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        apps.emptyTrash()
    }

    func perform(_ action: FDIconGesture, on tile: FDTile) {
        // Quitting, force quitting and closing everything ask first, and never touch Finder or Fluence itself.
        if [.quit, .forceQuit, .closeAll, .relaunch].contains(action) {
            guard let app = tile.running, app.bundleIdentifier != "com.apple.finder", app.processIdentifier != getpid(),
                  let rect = tileRect(tile) else { return }
            let verb: String
            switch action { case .quit: verb = "Quit"; case .forceQuit: verb = "Force Quit"; case .closeAll: verb = "Close All Windows of"; default: verb = "Relaunch" }
            FDController.shared.features.toast.confirm("\(verb) \(app.localizedName ?? "this app")?", near: rect) { [weak self] in self?.performNow(action, on: tile) }
            return
        }
        performNow(action, on: tile)
    }

    func performNow(_ action: FDIconGesture, on tile: FDTile) {
        let app = tile.running
        let wins: () -> [FDWindow] = { app.map { FDWindowService.windows(for: $0, settings: self.store.s) } ?? [] }
        switch action {
        case .none: break
        case .quit: app?.terminate()
        case .forceQuit: app?.forceTerminate()
        case .hideUnhide: app?.toggleHidden()
        case .minimizeAll: wins().filter { !$0.minimized }.forEach(FDWindowService.toggleMinimize)
        case .closeAll: wins().forEach(FDWindowService.close)
        case .newWindow:
            guard let app else { apps.open(tile); return }
            app.activate(options: [])
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0x2D, keyDown: down)
                e?.flags = .maskCommand
                e?.postToPid(app.processIdentifier)
            }
        case .showPreviews: showPreviews(for: tile)
        case .showInFinder: if let path = tile.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case .relaunch:
            guard let app, let url = app.bundleURL else { return }
            app.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
        case .showExpose:
            app?.activate(options: [])
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0x7D, keyDown: down)
                e?.flags = .maskControl
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    func gesture(_ kind: GestureKind) {
        let s = store.s
        guard s.gesturesEnabled, let tile = tileAtPointer(), tile.kind == .app else { return }
        let action: FDIconGesture
        switch kind { case .pinchIn: action = s.pinchIn; case .pinchOut: action = s.pinchOut; case .swipeToward: action = s.swipeToward }
        perform(action, on: tile)
    }

    func showProfileMenu() {
        let menu = NSMenu()
        for p in store.profiles where p.enabled {
            let item = NSMenuItem(title: p.name, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            item.state = p.id == store.activeProfileID ? .on : .off
            let id = p.id
            item.target = FDController.shared.features.profileMenuTarget
            item.action = #selector(ProfileMenuTarget.pick(_:))
            item.representedObject = id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Dock Settings…", action: #selector(ProfileMenuTarget.openSettings), keyEquivalent: "")
        settings.target = FDController.shared.features.profileMenuTarget
        menu.addItem(settings)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func showPreviews(for tile: FDTile) {
        guard !model.shelfOpen, !model.frozen, let app = tile.running, !excluded(app), let rect = tileRect(tile) else { return }
        FDController.shared.features.previews.show(app: app, anchor: rect, edge: store.s.edge, settings: store.s)
    }

    func excluded(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier.map { store.s.excludedPreviewApps.contains($0) } ?? false
    }

    /// Letter navigation: the next app in the dock whose name starts with `letter`.
    func jump(toLetter letter: String, cursor: inout [String: Int]) -> Bool {
        let matches = model.tiles.filter { $0.kind == .app && $0.name.lowercased().hasPrefix(letter) }
        guard !matches.isEmpty else { return false }
        let i = (cursor[letter] ?? -1) + 1
        cursor[letter] = i % matches.count
        activate(matches[i % matches.count])
        return true
    }
}
