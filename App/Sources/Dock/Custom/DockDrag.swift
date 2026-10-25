import AppKit
import SwiftUI

// Picking tiles up on the Fluence Dock: press and hold, then drag. The tile follows the pointer while the others
// slide aside and a plate marks where it will land; held over an app or folder it darkens that tile, and letting go
// there puts the two in a folder.

/// The name of the coordinate space the dock's tiles are measured and dragged in.
enum DockSpace {
    static let name = "fluence-dock"
}

/// The tile being carried.
struct DockDrag: Equatable {
    let id: UUID
    var pointer: CGPoint
    /// How far from the tile's centre it was picked up, so it stays under the same spot of the pointer.
    let grab: CGSize
    /// The app or folder the tile would go into if released now.
    var mergeTarget: UUID?
}

/// A press that may turn into a drag once it has been held long enough.
struct DockPress {
    let id: UUID
    let start: CGPoint
    var latest: CGPoint
    var task: Task<Void, Never>?
}

/// The pointer resting on a tile; when it has rested long enough, the tile makes a folder or the carried one moves in.
struct DockDwell {
    enum Zone: Equatable { case center, near }
    let target: UUID
    let zone: Zone
    var task: Task<Void, Never>?
}

/// The line that shows where dropped files will land.
struct DockDropLine: Equatable {
    var center: CGPoint
    var length: CGFloat
}

struct DockTileFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension FluenceDockController {
    private static let holdTime: Duration = .milliseconds(380)
    private static let editHoldTime: Duration = .milliseconds(120)
    private static let dwellTime: Duration = .milliseconds(320)
    /// After one move, the next waits for the tiles to settle so the pair don't swap back and forth.
    private static let settle: TimeInterval = 0.3

    /// Whether a click on a tile should act. A click that ends a drag, or follows one closely, must not.
    func clickAllowed(in model: FluenceDockModel) -> Bool {
        model.drag == nil && Date().timeIntervalSince(model.lastDragEnd) > 0.3
    }

    // MARK: Pointer events

    func pointerMoved(_ tile: DockTile, to point: CGPoint, in model: FluenceDockModel) {
        if model.drag?.id == tile.id {
            model.drag?.pointer = point
            evaluate(in: model)
            return
        }
        guard model.drag == nil, !tile.transient, tile.item.kind != .running else { return }
        if var press = model.press, press.id == tile.id {
            press.latest = point
            // Moving off before the hold is over is a swipe or a click, not a pick-up.
            if hypot(point.x - press.start.x, point.y - press.start.y) > 8 {
                press.task?.cancel()
                press.task = nil
            }
            model.press = press
            return
        }
        let delay = model.editing ? Self.editHoldTime : Self.holdTime
        let task = Task { @MainActor [weak model] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let model, let press = model.press, press.id == tile.id else { return }
            model.press?.task = nil
            self.beginDrag(tile, at: press.latest, in: model)
        }
        model.press = DockPress(id: tile.id, start: point, latest: point, task: task)
    }

    func pointerUp(_ tile: DockTile, in model: FluenceDockModel) {
        model.press?.task?.cancel()
        model.press = nil
        guard model.drag?.id == tile.id else { return }
        // Not inside the gesture's own update: a folder changes the dock's width, and resizing the window while
        // SwiftUI is still handling the event aborts the app.
        DispatchQueue.main.async { [self] in endDrag(in: model) }
    }

    // MARK: Carrying

    private func beginDrag(_ tile: DockTile, at point: CGPoint, in model: FluenceDockModel) {
        guard let frame = model.frames[tile.id] else { return }
        closePopover()
        DockWindowPreviews.shared.close()
        model.hovered = nil
        haptic()
        withAnimation(FluenceMotion.pop) {
            model.drag = DockDrag(id: tile.id, pointer: point,
                                  grab: CGSize(width: point.x - frame.midX, height: point.y - frame.midY))
        }
    }

    private func endDrag(in model: FluenceDockModel) {
        guard model.drag != nil else { return }
        model.dwell?.task?.cancel()
        model.dwell = nil
        let drag = model.drag
        model.lastDragEnd = Date()
        withAnimation(FluenceMotion.pop) { model.drag = nil }
        // The folder forms once the tile has let go: the dock changes width, and that waits for the drop to finish.
        if let drag, let target = drag.mergeTarget {
            let profile = model.profile.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in merge(drag.id, into: target, in: profile) }
        }
    }

    // MARK: What is under the pointer

    private func evaluate(in model: FluenceDockModel) {
        guard let drag = model.drag, let dragged = model.tiles.first(where: { $0.id == drag.id }) else { return }
        let point = drag.pointer
        let target = model.tiles.first {
            $0.id != drag.id && !$0.transient && model.frames[$0.id]?.contains(point) == true
        }
        guard let target, let frame = model.frames[target.id] else {
            clearDwell(in: model)
            setMerge(nil, in: model)
            return
        }
        let vertical = model.metrics.vertical
        let along = vertical ? (point.y - frame.minY) / max(frame.height, 1) : (point.x - frame.minX) / max(frame.width, 1)
        let mergeable = dragged.item.kind == .app && (target.item.kind == .app || target.item.kind == .folder)
        guard mergeable else {
            clearDwell(in: model)
            setMerge(nil, in: model)
            reorder(drag.id, onto: target.id, in: model)
            return
        }
        let ids = model.tiles.map(\.id)
        let forward = (ids.firstIndex(of: target.id) ?? 0) > (ids.firstIndex(of: drag.id) ?? 0)
        // Past the middle, on the far side, is going through the tile; resting on the middle is going into it.
        if forward ? along > 0.72 : along < 0.28 {
            clearDwell(in: model)
            setMerge(nil, in: model)
            reorder(drag.id, onto: target.id, in: model)
            return
        }
        let zone: DockDwell.Zone = (0.28...0.72).contains(along) ? .center : .near
        if zone == .near { setMerge(nil, in: model) }
        if let dwell = model.dwell, dwell.target == target.id, dwell.zone == zone { return }
        clearDwell(in: model)
        let task = Task { @MainActor [weak model] in
            try? await Task.sleep(for: Self.dwellTime)
            guard !Task.isCancelled, let model, let dwell = model.dwell, dwell.target == target.id else { return }
            switch dwell.zone {
            case .center: self.setMerge(target.id, in: model)
            case .near: self.reorder(drag.id, onto: target.id, in: model)
            }
        }
        model.dwell = DockDwell(target: target.id, zone: zone, task: task)
    }

    private func clearDwell(in model: FluenceDockModel) {
        model.dwell?.task?.cancel()
        model.dwell = nil
    }

    private func setMerge(_ id: UUID?, in model: FluenceDockModel) {
        guard model.drag != nil, model.drag?.mergeTarget != id else { return }
        if id != nil { haptic() }
        withAnimation(FluenceMotion.swap) { model.drag?.mergeTarget = id }
    }

    private func reorder(_ id: UUID, onto target: UUID, in model: FluenceDockModel) {
        guard Date().timeIntervalSince(model.reorderedAt) > Self.settle else { return }
        model.reorderedAt = Date()
        haptic()
        move(id, onto: target, in: model.profile.id)
    }

    private func haptic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Folders

    /// Puts an app into the app or folder it was dropped on. Two apps become a new folder where the second one was.
    private func merge(_ draggedID: UUID, into targetID: UUID, in profile: UUID) {
        withAnimation(FluenceMotion.resize) {
            DockProfileStore.shared.update(profile) { profile in
                guard let from = profile.items.firstIndex(where: { $0.id == draggedID }), profile.items[from].kind == .app,
                      let to = profile.items.firstIndex(where: { $0.id == targetID }) else { return }
                let dragged = profile.items[from]
                switch profile.items[to].kind {
                case .folder:
                    profile.items[to].children = (profile.items[to].children ?? []) + [dragged]
                case .app:
                    profile.items[to] = .folder([profile.items[to], dragged])
                default:
                    return
                }
                profile.items.removeAll { $0.id == draggedID }
            }
        }
    }

    func renameFolder(_ id: UUID, to name: String, in profile: UUID) {
        DockProfileStore.shared.update(profile) { profile in
            if let index = profile.items.firstIndex(where: { $0.id == id }) { profile.items[index].name = name }
        }
    }

    /// Takes an app out of a folder and puts it on the dock just after it. A folder left empty goes.
    func removeFromFolder(_ appID: UUID, folder: UUID, in profile: UUID) {
        withAnimation(FluenceMotion.resize) {
            DockProfileStore.shared.update(profile) { profile in
                guard let index = profile.items.firstIndex(where: { $0.id == folder }),
                      let child = profile.items[index].children?.first(where: { $0.id == appID }) else { return }
                profile.items[index].children?.removeAll { $0.id == appID }
                profile.items.insert(child, at: index + 1)
            }
        }
    }

    /// Dissolves a folder: its apps take its place on the dock.
    func ungroup(_ folder: UUID, in profile: UUID) {
        closePopover()
        withAnimation(FluenceMotion.resize) {
            DockProfileStore.shared.update(profile) { profile in
                guard let index = profile.items.firstIndex(where: { $0.id == folder }) else { return }
                let apps = profile.items[index].children ?? []
                profile.items.replaceSubrange(index...index, with: apps)
            }
        }
    }
}

// MARK: Adding apps by dropping them

extension FluenceDockController {
    /// The apps among dropped files, as dock items.
    private static func appItems(in urls: [URL]) -> [DockItem] {
        urls.compactMap { url in
            guard url.pathExtension.lowercased() == "app", let id = Bundle(url: url)?.bundleIdentifier else { return nil }
            return .app(bundleID: id, path: url.path)
        }
    }

    static func containsApps(_ urls: [URL]) -> Bool { !appItems(in: urls).isEmpty }

    /// True when everything dropped is a folder (or an alias to one), so the drop means "put these on the dock".
    static func isOnlyFolders(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { DockBarController.folderURL(from: $0) != nil }
    }

    /// Dock items for the folders among dropped files. Each is registered as a folder widget, the same kind as the
    /// Downloads item, so it shows, opens and is set up exactly like it. A folder already registered keeps its path.
    @MainActor
    private static func folderItems(in urls: [URL]) -> [DockItem] {
        urls.compactMap { DockBarController.shared.registerFolder($0) }.map { .widget($0) }
    }

    /// Adds dropped apps and folders to the dock: at the slot nearest `point` (in the dock's coordinate space), or
    /// after the tile `after`. Apps and folders already on the dock, or apps in one of its folders, stay where they
    /// are. Anything else dropped is ignored.
    func addApps(_ urls: [URL], near point: CGPoint? = nil, after tile: UUID? = nil, in model: FluenceDockModel) {
        let fresh = Self.appItems(in: urls) + Self.folderItems(in: urls)
        guard !fresh.isEmpty else { return }
        withAnimation(FluenceMotion.resize) {
            DockProfileStore.shared.update(model.profile.id) { profile in
                var known = Set<String>()
                for item in profile.allItems {
                    for entry in item.kind == .folder ? item.children ?? [] : [item] where entry.kind == .app || entry.kind == .widget {
                        known.insert(entry.kind.rawValue + ":" + entry.ref)
                    }
                }
                let added = fresh.filter { known.insert($0.kind.rawValue + ":" + $0.ref).inserted }
                guard !added.isEmpty else { return }
                var slot = profile.items.count
                if let tile, let index = profile.items.firstIndex(where: { $0.id == tile }) {
                    slot = index + 1
                } else if let point, let found = insertionSlot(near: point, in: model, items: profile.items) {
                    slot = found.slot
                }
                profile.items.insert(contentsOf: added, at: min(slot, profile.items.count))
            }
        }
    }
}

extension FluenceDockController {
    /// Where files dropped at `point` (along the dock) would go among `items`, and the line that shows it: before or
    /// after the nearest tile, by which side of its middle the pointer is on.
    func insertionSlot(near point: CGPoint, in model: FluenceDockModel, items: [DockItem]) -> (slot: Int, line: DockDropLine)? {
        let vertical = model.metrics.vertical
        let candidates = model.tiles
            .filter { tile in !tile.transient && items.contains { $0.id == tile.id } }
            .compactMap { tile in model.frames[tile.id].map { (tile.id, $0) } }
        let along = vertical ? point.y : point.x
        let nearest = candidates.min {
            abs((vertical ? $0.1.midY : $0.1.midX) - along) < abs((vertical ? $1.1.midY : $1.1.midX) - along)
        }
        guard let (id, frame) = nearest, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let after = along > (vertical ? frame.midY : frame.midX)
        let gap = model.metrics.spacing / 2 + 1
        let line: DockDropLine
        if vertical {
            line = DockDropLine(center: CGPoint(x: frame.midX, y: after ? frame.maxY + gap : frame.minY - gap), length: frame.width * 0.8)
        } else {
            line = DockDropLine(center: CGPoint(x: after ? frame.maxX + gap : frame.minX - gap, y: frame.midY), length: frame.height * 0.8)
        }
        return (after ? index + 1 : index, line)
    }
}

/// Takes apps dropped on the dock (from the Applications folder, say) and adds them where they were dropped.
struct DockAppsDropDelegate: DropDelegate {
    let model: FluenceDockModel
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false; model.dropLine = nil }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let items = DockProfileStore.shared.profile(model.profile.id)?.items ?? []
        model.dropLine = FluenceDockController.shared.insertionSlot(near: info.location, in: model, items: items)?.line
        return DropProposal(operation: .copy)
    }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        model.dropLine = nil
        let point = info.location
        FileDrop.urls(from: info.itemProviders(for: [.fileURL])) { urls in
            FluenceDockController.shared.addApps(urls, near: point, in: model)
        }
        return true
    }
}

// MARK: Self-test

extension FluenceDockController {
    /// `--dock-merge-selftest` makes the first two apps of the first profile into a folder a few seconds after
    /// launch, then drops a third into it, so the folder path can be checked without a pointer.
    func runMergeSelfTestIfAsked() {
        guard CommandLine.arguments.contains("--dock-merge-selftest") else { return }
        for (delay, step) in [(3.0, 0), (6.0, 1), (9.0, 2)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                guard let profile = DockProfileStore.shared.profiles.first else { return }
                let apps = profile.items
                switch step {
                case 0 where apps.count > 1: merge(apps[0].id, into: apps[1].id, in: profile.id)
                case 1:
                    if let folder = apps.first(where: { $0.kind == .folder }), let app = apps.first(where: { $0.kind == .app }) {
                        merge(app.id, into: folder.id, in: profile.id)
                    }
                default:
                    if let folder = apps.first(where: { $0.kind == .folder }) { ungroup(folder.id, in: profile.id) }
                }
                NSLog("Dock merge selftest step %d: %@", step, DockProfileStore.shared.profiles.first?.items.map { "\($0.kind.rawValue):\($0.children?.count ?? 0)" }.joined(separator: ",") ?? "")
            }
        }
    }
}

extension FluenceDockController {
    /// `--dock-drag-selftest` carries the first tile over the second as a hand would, through the same entry points.
    func runDragSelfTestIfAsked() {
        guard CommandLine.arguments.contains("--dock-drag-selftest") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
            guard let model = firstDockModel, model.tiles.count > 2,
                  let a = model.frames[model.tiles[0].id], let b = model.frames[model.tiles[1].id] else { NSLog("Drag selftest: no frames"); return }
            let tile = model.tiles[0]
            let start = CGPoint(x: a.midX, y: a.midY)
            pointerMoved(tile, to: start, in: model)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                let end = CGPoint(x: b.midX, y: b.midY)
                for step in 1...20 {
                    let t = CGFloat(step) / 20
                    self.pointerMoved(tile, to: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), in: model)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                try? await Task.sleep(for: .milliseconds(900))
                self.pointerUp(tile, in: model)
                NSLog("Drag selftest finished")
            }
        }
    }
}

extension FluenceDockController {
    /// `--dock-page-selftest` turns to the next page and back, as a swipe would, to check the transition.
    func runPageSelfTestIfAsked() {
        guard CommandLine.arguments.contains("--dock-page-selftest") else { return }
        for (delay, delta) in [(4.0, 1), (9.0, -1)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                if let model = firstDockModel { step(delta, in: model) }
            }
        }
    }
}

extension FluenceDockController {
    /// `--dock-folder-selftest <report> <scratch folder>` drops a folder, a symlink and an alias to it, a plain file
    /// and a repeat of the folder on the dock through the drop handler, then writes what the dock holds to the report.
    func runFolderDropSelfTestIfAsked() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--dock-folder-selftest"), args.indices.contains(flag + 2) else { return }
        let report = URL(fileURLWithPath: args[flag + 1]), scratch = URL(fileURLWithPath: args[flag + 2])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
            guard let model = firstDockModel else { return }
            let fm = FileManager.default
            let folder = scratch.appendingPathComponent("Dropped Folder"), link = scratch.appendingPathComponent("link-to-folder")
            let alias = scratch.appendingPathComponent("alias-to-folder"), file = scratch.appendingPathComponent("note.txt")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "hello".write(to: folder.appendingPathComponent("inside.txt"), atomically: true, encoding: .utf8)
            try? "x".write(to: file, atomically: true, encoding: .utf8)
            try? fm.createSymbolicLink(at: link, withDestinationURL: folder)
            if let data = try? folder.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil) {
                try? URL.writeBookmarkData(data, to: alias)
            }
            var lines: [String] = []
            @MainActor func snapshot(_ label: String) {
                let items = DockProfileStore.shared.profiles.first { $0.id == model.profile.id }?.allItems ?? []
                lines.append(label + ": " + items.filter { $0.ref.hasPrefix("folder:") }.map(\.ref).joined(separator: " | "))
            }
            snapshot("before")
            addApps([file], in: model); snapshot("file only")
            addApps([folder, file], in: model); snapshot("folder+file")
            addApps([folder], in: model); snapshot("repeat folder")
            addApps([link, alias], in: model); snapshot("symlink+alias")
            lines.append("only folders: \(Self.isOnlyFolders([folder, link, alias])), with file: \(Self.isOnlyFolders([folder, file]))")
            lines.append("registered: " + DockBarController.shared.folders().map(\.path).joined(separator: " | "))
            try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        }
    }
}
