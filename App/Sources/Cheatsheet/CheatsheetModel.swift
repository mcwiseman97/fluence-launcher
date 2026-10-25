import AppKit
import FluenceTools
import Observation

enum CheatFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case shortcuts = "Keys"
    case gestures = "Gestures"
    case unassigned = "Unset"

    var id: String { rawValue }
}

/// Why a shortcut was refused, shown under the row it was meant for.
struct CheatWarning: Equatable {
    var message: String
    /// The entry that already owns the shortcut, so the warning can lead you to it.
    var ownerEntryID: String?
    var ownerTitle: String?
}

/// What the Cheatsheet window remembers while it is open: the search, the filter, and the one shortcut being recorded.
@MainActor
@Observable
final class CheatsheetModel {
    static let shared = CheatsheetModel()

    var query = ""
    var filter = CheatFilter.all
    /// Bumped when the window comes forward, so the catalog is read again (settings may have changed elsewhere).
    private(set) var revision = 0
    private(set) var recordingID: String?
    var warnings: [String: CheatWarning] = [:]
    /// The entry that is briefly highlighted after a jump to it.
    var flashID: String?
    /// Set to scroll the list to an entry.
    var scrollTarget: String?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var flashTask: Task<Void, Never>?

    func refresh() { revision += 1 }

    // MARK: Recording a shortcut

    func toggleRecording(_ id: String) {
        recordingID == id ? cancelRecording() : beginRecording(id)
    }

    func beginRecording(_ id: String) {
        cancelRecording()
        warnings[id] = nil
        recordingID = id
        // The real shortcuts are released while a key is awaited, so pressing one records it instead of running it.
        ShortcutStore.shared.isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let carried = UncheckedEvent(event: event)
            let taken = MainActor.assumeIsolated { self?.handle(carried.event) == true }
            return taken ? nil : event
        }
    }

    /// Stops listening and hands the shortcuts back. Safe to call at any time.
    func cancelRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recordingID != nil else { return }
        recordingID = nil
        ShortcutStore.shared.isRecording = false
    }

    /// Returns true when the key was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let id = recordingID else { return false }
        if event.isARepeat { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Shortcut.Modifier = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        if modifiers.isEmpty && event.keyCode == 53 {                                   // Escape cancels
            cancelRecording()
            return true
        }
        if modifiers.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {         // Delete clears
            clear(id)
            return true
        }
        assign(Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers), to: id)
        return true
    }

    private func assign(_ shortcut: Shortcut, to id: String) {
        let store = ShortcutStore.shared
        // The released shortcuts are handed back before the change, so the store re-registers once.
        cancelRecording()
        if let issue = store.set(shortcut, for: id) {
            warnings[id] = warning(for: issue, shortcut: shortcut, id: id)
        } else {
            warnings[id] = nil
        }
    }

    func clear(_ id: String) {
        cancelRecording()
        warnings[id] = nil
        ShortcutStore.shared.set(nil, for: id)
    }

    private func warning(for issue: ShortcutIssue, shortcut: Shortcut, id: String) -> CheatWarning {
        let store = ShortcutStore.shared
        switch issue {
        case .assigned(let title):
            var owner = store.map.bindings.first { $0.key != id && $0.value == shortcut }?.key
            if owner == nil, shortcut == .optionSpace, id != ShortcutStore.launcherID { owner = ShortcutStore.launcherID }
            return CheatWarning(
                message: "\(shortcut.display) is already assigned to “\(title)”. Change that binding first, then set it here.",
                ownerEntryID: owner, ownerTitle: title
            )
        case .reserved(let owner):
            return CheatWarning(message: "\(shortcut.display) isn’t available: \(owner) already uses it.")
        case .invalid(let reason):
            return CheatWarning(message: reason)
        }
    }

    // MARK: Moving around

    /// Clears any search that would hide `id`, scrolls to it and highlights it for a moment.
    func jump(to id: String) {
        query = ""
        filter = .all
        flashID = id
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            // The full list has to be back on screen before it can be scrolled.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.scrollTarget = id
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            self?.flashID = nil
        }
    }

    func openSettings(pane: String) {
        SettingsNavigator.shared.request = pane
        AppDelegate.shared?.openSettings()
    }
}
