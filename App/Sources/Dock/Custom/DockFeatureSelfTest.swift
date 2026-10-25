import AppKit
import SwiftUI

extension FluenceDockController {
    /// `--dock-feature-selftest <report> <scratch folder>` drives keyboard control, layout snapshots, folder-drop undo,
    /// Recents and the window intel through the same entry points the dock uses, and writes what happened to the report.
    func runFeatureSelfTestIfAsked() {
        let args = CommandLine.arguments
        if args.contains("--dock-keyboard-demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [self] in toggleKeyboardFocus() }
        }
        guard let flag = args.firstIndex(of: "--dock-feature-selftest"), args.indices.contains(flag + 2) else { return }
        let report = URL(fileURLWithPath: args[flag + 1]), scratch = URL(fileURLWithPath: args[flag + 2])
        Task { @MainActor in
            var lines: [String] = []
            func log(_ text: String) {
                lines.append(text)
                try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
            }
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            @MainActor func press(_ code: CGKeyCode) {
                let source = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)?.postToPid(getpid())
                }
            }
            await pause(5)
            guard let model = firstDockModel else { log("no dock"); return }
            let tiles = interactiveTiles(model)
            log("tiles: " + tiles.map(\.title).joined(separator: " | "))
            @MainActor func focusTitle() -> String { tiles.first { $0.id == model.keyFocus }?.title ?? "nil" }
            let panel = instances.values.first { $0.model === model }!.panel

            // Keyboard control
            let shortcut = ShortcutStore.shared.shortcut(for: Self.focusShortcutID)
            log("focus shortcut: \(shortcut?.display ?? "none"), failure: \(ShortcutStore.shared.failures[Self.focusShortcutID] ?? "none")")
            let front0 = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
            toggleKeyboardFocus(); await pause(0.5)
            log("keyboard active=\(isKeyboardActive) panelKey=\(panel.isKeyWindow) focus=\(focusTitle())")
            press(125); await pause(0.3); log("after down: \(focusTitle())")
            press(20); await pause(0.3); log("after '3': \(focusTitle())")
            press(18); await pause(0.3); log("after '1': \(focusTitle())")
            press(45); await pause(0.3); log("after 'n' type-ahead: \(focusTitle())")
            press(49); await pause(0.8); log("after space: previews=\(DockWindowPreviews.shared.isShowing) selected=\(DockWindowPreviews.shared.selectedTitle ?? "-")")
            press(53); await pause(0.3); log("after esc: previews=\(DockWindowPreviews.shared.isShowing) active=\(isKeyboardActive)")
            press(53); await pause(0.6)
            log("after 2nd esc: active=\(isKeyboardActive) panelKey=\(panel.isKeyWindow) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?") (was \(front0))")

            // Layout snapshots
            let store = DockProfileStore.shared
            let snap = store.snapshot()
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            let data = (try? encoder.encode(snap)) ?? Data()
            do {
                let (restored, rep) = try DockLayoutSnapshot.validated(data)
                log("snapshot roundtrip ok: profiles=\(restored.profiles.count) tiles=\(rep.tileCount)")
            } catch { log("snapshot roundtrip FAILED: \(error.localizedDescription)") }
            @MainActor func attempt(_ label: String, _ bytes: Data) {
                do { _ = try DockLayoutSnapshot.validated(bytes); log("\(label): ACCEPTED") }
                catch { log("\(label): rejected (\(error.localizedDescription))") }
            }
            attempt("garbage", Data("not json".utf8))
            attempt("wrong format", Data(#"{"format":"x","version":1,"profiles":[]}"#.utf8))
            attempt("future version", Data(#"{"format":"fluence-dock-layout","version":99,"profiles":[]}"#.utf8))
            attempt("no profiles", Data(#"{"format":"fluence-dock-layout","version":1,"profiles":[]}"#.utf8))
            attempt("oversize", Data(count: DockLayoutSnapshot.sizeLimit + 1))
            let hostile = #"{"format":"fluence-dock-layout","version":1,"profiles":[{"name":"Hostile","items":[{"id":"11111111-1111-1111-1111-111111111111","kind":"app","ref":"x.y","path":"/tmp/evil.sh","wide":false},{"id":"22222222-2222-2222-2222-222222222222","kind":"app","ref":"x.z","path":"/Applications/../tmp/a.app","wide":false},{"id":"33333333-3333-3333-3333-333333333333","kind":"app","ref":"x.ok","path":"/Applications/Safari.app","wide":false},{"kind":"bogus"}]},{"nonsense":1}],"folders":["relative","/tmp/../etc"]}"#
            if let (s, r) = try? DockLayoutSnapshot.validated(Data(hostile.utf8)) {
                log("hostile: profiles=\(s.profiles.count) paths=\(s.profiles[0].allItems.map(\.path)) cleared=\(r.clearedPaths) skipped=\(r.skippedProfiles) folders=\(s.folders)")
            } else { log("hostile: rejected") }
            let before = store.profiles.count
            store.apply(snap, replacing: false)
            log("merge import: profiles \(before) -> \(store.profiles.count)")
            if let added = store.profiles.last, store.profiles.count > before { store.delete(added.id) }
            let dir = store.backupDirectory
            let wrote = DockBackups.record(store.snapshot(), in: dir, force: true, manual: true)
            log("backup written=\(wrote) entries=\(DockBackups.entries(in: dir).count) dir=\(dir.path)")

            // Folder drop with undo
            let fm = FileManager.default
            let folder = scratch.appendingPathComponent("DropTarget"), source = scratch.appendingPathComponent("Source")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? fm.createDirectory(at: source, withIntermediateDirectories: true)
            let a = source.appendingPathComponent("a.txt"), b = source.appendingPathComponent("b.txt")
            try? "a".write(to: a, atomically: true, encoding: .utf8); try? "b".write(to: b, atomically: true, encoding: .utf8)
            FolderDrop.transfer([a, b], into: folder); await pause(1.2)
            log("after drop: target=\(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()) source=\(((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).sorted()) undoable=\(FolderDrop.last?.records.count ?? 0)")
            FolderDrop.undo(); await pause(1.2)
            log("after undo: target=\(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()) source=\(((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).sorted())")

            // Recents and window intel
            RecentFiles.shared.refresh(force: true); await pause(3)
            log("recents: \(RecentFiles.shared.items.count) items, first=\(RecentFiles.shared.items.first?.lastPathComponent ?? "-")")
            let intel = DockAppIntel.shared
            intel.refreshWindows(force: true)
            log("windows by app: " + intel.windows.map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", "))
            log("spaces private=\(DockSpaces.privateEnabled) available=\(DockSpaces.isAvailable) layout=\(intel.spaceLayout.map { "\($0.byDisplay.mapValues(\.count)) current=\($0.current.count)" } ?? "nil")")
            intel.refreshMenus(for: "com.apple.finder"); await pause(2)
            log("finder menus: new=\(intel.menus["com.apple.finder"]?.new?.title ?? "-") recents=\(intel.menus["com.apple.finder"]?.recents.count ?? -1) axTrusted=\(AXIsProcessTrusted())")
            log("leases: nowplaying/notifications widgets on dock=\(model.profile.allItems.filter { $0.kind == .widget }.map(\.ref))")
            log("DONE")
        }
    }
}
