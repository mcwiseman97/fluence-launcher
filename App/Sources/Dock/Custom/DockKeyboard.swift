import AppKit
import FluenceTools
import SwiftUI

// Keyboard control of the Fluence Dock. A shortcut (Settings → Fluence Dock) puts the keyboard on the dock:
// ← → (or ↑ ↓ on a side dock) move between tiles, Return opens one, Space shows an app's window previews, the
// digits jump to a slot, letters jump to a name, Esc leaves. The dock's window only takes the keyboard while this is
// on, and never makes Fluence the active app, so nothing is stolen from whatever is in front otherwise. Every move
// is announced to VoiceOver.

/// An event handed across the main-actor boundary of a local monitor, which already runs on the main thread.
struct UncheckedEvent: @unchecked Sendable { let event: NSEvent }

struct DockKeyboardState {
    weak var model: FluenceDockModel?
    var monitor: Any?
    var previousApp: NSRunningApplication?
}

extension DockTile {
    /// The name a person (and VoiceOver) knows the tile by.
    @MainActor var title: String {
        switch item.kind {
        case .app: DockAppsModel.shared.name(for: item)
        case .widget: widget?.title ?? "Widget"
        case .trash: "Trash"
        case .folder: item.name ?? "Folder"
        case .running: "Running Apps"
        case .spacer: "Spacer"
        case .divider: "Divider"
        }
    }

    /// Tiles the keyboard can land on.
    var isInteractive: Bool { item.kind == .app || item.kind == .widget || item.kind == .folder || item.kind == .trash }
}

extension FluenceDockController {
    static let focusShortcutID = "fdock:focus"
    static var shortcutTitles: [String: String] {
        [focusShortcutID: String(localized: "Fluence Dock: Control with the keyboard")]
    }

    func shortcutActions() -> [String: () -> Void] {
        [Self.focusShortcutID: { FluenceDockController.shared.toggleKeyboardFocus() }]
    }

    /// Gives the shortcut a starting combination the first time, when nothing else uses it.
    func seedFocusShortcut() {
        let key = "fluenceDockFocusShortcutSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let store = ShortcutStore.shared
        if store.map.bindings[Self.focusShortcutID] == nil {
            store.set(Shortcut(keyCode: 2, modifiers: [.control, .option]), for: Self.focusShortcutID)    // ⌃⌥D
        }
    }

    var isKeyboardActive: Bool { keyboard.model != nil }

    func interactiveTiles(_ model: FluenceDockModel) -> [DockTile] { model.tiles.filter(\.isInteractive) }

    // MARK: Entering and leaving

    func toggleKeyboardFocus() {
        if isKeyboardActive { exitKeyboard(); return }
        guard isEnabled else { return }
        let pointer = NSEvent.mouseLocation
        let candidates = instances.values.filter { $0.model.profile.features.keyboardControl && !$0.model.editing }
        guard let instance = candidates.first(where: { $0.screenFrame.contains(pointer) }) ?? candidates.first else {
            NSSound.beep()
            return
        }
        enterKeyboard(instance)
    }

    private func enterKeyboard(_ instance: Instance) {
        let model = instance.model
        let tiles = interactiveTiles(model)
        guard !tiles.isEmpty else { NSSound.beep(); return }
        closePopover(relayout: false)
        DockWindowPreviews.shared.close()
        if model.tuckedAway { setTucked(false, instance) }
        let front = NSWorkspace.shared.frontmostApplication
        keyboard.previousApp = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front
        let start = tiles.first { $0.item.kind == .app && $0.item.ref == front?.bundleIdentifier } ?? tiles[0]
        keyboard.model = model
        withAnimation(FluenceMotion.hover) {
            model.keyboardActive = true
            model.keyFocus = start.id
            model.hovered = nil
        }
        instance.panel.allowsKey = true
        instance.panel.onResignKey = { [weak self] in
            DispatchQueue.main.async { self?.keyboardLostKey() }
        }
        instance.panel.makeKeyAndOrderFront(nil)
        keyboard.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let carried = UncheckedEvent(event: event)
            let taken = MainActor.assumeIsolated { FluenceDockController.shared.keyDown(carried.event) == nil }
            return taken ? nil : event
        }
        announce("Fluence Dock, \(tiles.count) items. \(describe(start, in: tiles)). Arrow keys move, Return opens, Space shows windows, Escape leaves.", in: model)
    }

    /// Leaves keyboard control. The app that was in front gets the keyboard back unless something else is being opened.
    func exitKeyboard(restoring: Bool = true) {
        guard let model = keyboard.model else { return }
        if let monitor = keyboard.monitor { NSEvent.removeMonitor(monitor) }
        keyboard.monitor = nil
        keyboard.model = nil
        DockWindowPreviews.shared.close()
        withAnimation(FluenceMotion.hover) {
            model.keyboardActive = false
            model.keyFocus = nil
        }
        if let panel = instances.values.first(where: { $0.model === model })?.panel {
            panel.onResignKey = nil
            panel.allowsKey = false
            // Handing the keyboard back: the window leaves and returns without ever being the active app's.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        if restoring, let previous = keyboard.previousApp, !previous.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != previous.processIdentifier {
            previous.activate()
        }
        keyboard.previousApp = nil
    }

    private func keyboardLostKey() {
        guard isKeyboardActive else { return }
        // Something else took the keyboard (a popup, a click in another app): keyboard control is over.
        exitKeyboard(restoring: false)
    }

    // MARK: Keys

    private func keyDown(_ event: NSEvent) -> NSEvent? {
        guard let model = keyboard.model,
              let panel = instances.values.first(where: { $0.model === model })?.panel, panel.isKeyWindow else { return event }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
        let tiles = interactiveTiles(model)
        guard !tiles.isEmpty else { exitKeyboard(); return nil }
        let previews = DockWindowPreviews.shared
        let key = event.keyCode
        let edge = model.profile.edge
        let vertical = model.metrics.vertical

        // Window previews are up: ← → choose, Return raises, Space or Esc closes them.
        if previews.isShowing {
            switch key {
            case 123: previews.moveSelection(-1); announceSelection(previews, in: model); return nil
            case 124: previews.moveSelection(1); announceSelection(previews, in: model); return nil
            case 36, 76:
                if previews.activateSelection() { exitKeyboard(restoring: false) }
                return nil
            case 49, 53: previews.close(); announce("Previews closed", in: model); return nil
            case 125 where edge == .bottom: previews.close(); return nil
            default: previews.close()
            }
        }

        let index = tiles.firstIndex { $0.id == model.keyFocus } ?? 0
        let backKey: UInt16 = vertical ? 126 : 123
        let forwardKey: UInt16 = vertical ? 125 : 124
        let openKey: UInt16 = edge == .bottom ? 126 : (edge == .left ? 124 : 123)

        switch key {
        case 53:
            exitKeyboard()
        case 48:
            focus(tiles, index + (event.modifierFlags.contains(.shift) ? -1 : 1), in: model)
        case backKey:
            focus(tiles, index - 1, in: model)
        case forwardKey:
            focus(tiles, index + 1, in: model)
        case 115:
            focus(tiles, 0, in: model)
        case 119:
            focus(tiles, tiles.count - 1, in: model)
        case 36, 76:
            activate(tiles[index], in: model)
        case 49:
            space(tiles[index], in: model)
        case openKey:
            if tiles[index].item.kind == .app { showPreviews(tiles[index], in: model) } else { activate(tiles[index], in: model) }
        default:
            jump(by: event, tiles: tiles, index: index, in: model)
        }
        return nil
    }

    /// Digits go to a slot (the same digit again opens it); letters go to the next name that starts with them.
    private func jump(by event: NSEvent, tiles: [DockTile], index: Int, in model: FluenceDockModel) {
        guard let text = event.charactersIgnoringModifiers?.lowercased(), text.count == 1, let char = text.first else { return }
        if let digit = char.wholeNumberValue, char.isASCII {
            let slot = digit == 0 ? 10 : digit
            guard slot <= tiles.count else { NSSound.beep(); return }
            if slot - 1 == index { activate(tiles[index], in: model) } else { focus(tiles, slot - 1, in: model) }
            return
        }
        guard char.isLetter else { return }
        if Date().timeIntervalSince(model.typeAheadAt) > 0.9 { model.typeAhead = "" }
        model.typeAheadAt = Date()
        model.typeAhead.append(char)
        let word = model.typeAhead
        // One letter repeated walks through the names that share it; more letters narrow the search.
        let cycling = word.allSatisfy { $0 == word.first }
        let prefix = cycling ? String(word.first!) : word
        let order = (1...tiles.count).map { (index + ($0 - (cycling ? 0 : 1))) % tiles.count }
        if let hit = order.first(where: { tiles[$0].title.lowercased().hasPrefix(prefix) }) {
            focus(tiles, hit, in: model)
        } else {
            NSSound.beep()
        }
    }

    private func focus(_ tiles: [DockTile], _ index: Int, in model: FluenceDockModel) {
        let wrapped = ((index % tiles.count) + tiles.count) % tiles.count
        let tile = tiles[wrapped]
        withAnimation(FluenceMotion.hover) { model.keyFocus = tile.id }
        announce(describe(tile, in: tiles), in: model)
    }

    private func describe(_ tile: DockTile, in tiles: [DockTile]) -> String {
        let place = (tiles.firstIndex { $0.id == tile.id } ?? 0) + 1
        var parts = [tile.title]
        if tile.item.kind == .app, apps.isRunning(tile.item.ref) { parts.append("running") }
        if let value = tile.widget?.accessibilityValue?(), !value.isEmpty { parts.append(value) }
        parts.append("\(place) of \(tiles.count)")
        return parts.joined(separator: ", ")
    }

    private func activate(_ tile: DockTile, in model: FluenceDockModel) {
        switch tile.item.kind {
        case .app:
            exitKeyboard(restoring: false)
            apps.activate(tile.item, hideIfFront: false)
        case .trash:
            exitKeyboard(restoring: false)
            apps.openTrash()
        case .widget, .folder:
            guard let widget = tile.widget else { return }
            exitKeyboard(restoring: false)
            toggle(widget, in: model)
        default:
            break
        }
    }

    private func space(_ tile: DockTile, in model: FluenceDockModel) {
        if tile.item.kind == .app { showPreviews(tile, in: model) } else { activate(tile, in: model) }
    }

    private func showPreviews(_ tile: DockTile, in model: FluenceDockModel) {
        guard apps.isRunning(tile.item.ref), let rect = tileScreenRect(tile, in: model),
              let instance = instances.values.first(where: { $0.model === model }) else {
            announce("\(tile.title) is not running", in: model)
            return
        }
        let count = DockWindowPreviews.shared.showForKeyboard(tile, in: model, rect: rect, screen: instance.visibleFrame)
        if count == 0 {
            announce("\(tile.title) has no windows on this desktop", in: model)
        } else {
            announce("\(count) window\(count == 1 ? "" : "s"). Left and right choose, Return opens, Escape closes.", in: model)
        }
    }

    private func announceSelection(_ previews: DockWindowPreviews, in model: FluenceDockModel) {
        if let title = previews.selectedTitle { announce(title, in: model) }
    }

    func announce(_ text: String, in model: FluenceDockModel) {
        guard let panel = instances.values.first(where: { $0.model === model })?.panel else { return }
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
