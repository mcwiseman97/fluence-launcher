import Foundation
import Observation

/// Turns a macOS Focus on and off for the notch. macOS gives apps no way to set Focus directly, so this runs the
/// shortcuts chosen in Settings (built with the Shortcuts app's "Set Focus" action). Several things can want Focus at
/// once (a Pomodoro, a meeting, a profile); it stays on until none of them do.
@MainActor
@Observable
final class FocusBridge {
    static let shared = FocusBridge()

    enum Reason: String, Sendable { case pomodoro, event, profile, manual }

    private(set) var reasons: Set<Reason> = []
    private(set) var lastMessage: String?

    var isOn: Bool { !reasons.isEmpty }
    var isConfigured: Bool { !NotchPreferences.shared.data.focusOnShortcut.isEmpty }

    /// The Focus macOS reports, read from its own state file when this Mac allows it (it may need Full Disk Access).
    /// Refreshed by `refreshSystemFocus()`, never while drawing.
    private(set) var systemFocusName: String?

    func refreshSystemFocus() {
        let name = Self.readSystemFocus()
        if name != systemFocusName { systemFocusName = name }
    }

    nonisolated private static func readSystemFocus() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
        guard let data = try? Data(contentsOf: url), data.count < 2_000_000,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]],
              let records = entries.first?["storeAssertionRecords"] as? [[String: Any]], !records.isEmpty else { return nil }
        let mode = (records.last?["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String ?? ""
        if mode.contains("sleep") { return String(localized: "Sleep") }
        if mode.contains("work") { return String(localized: "Work") }
        if mode.contains("personal") { return String(localized: "Personal") }
        if mode.contains("driving") { return String(localized: "Driving") }
        return String(localized: "Do Not Disturb")
    }

    func setFocus(_ on: Bool, reason: Reason) {
        let wasOn = isOn
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        guard wasOn != isOn else { return }
        let prefs = NotchPreferences.shared.data
        let name = isOn ? prefs.focusOnShortcut : prefs.focusOffShortcut
        guard !name.isEmpty else {
            lastMessage = isOn ? String(localized: "Choose a Focus shortcut in Settings › Fluence Notch.") : nil
            return
        }
        run(name)
    }

    func toggleManual() { setFocus(!reasons.contains(.manual), reason: .manual) }

    private func run(_ name: String) {
        Task {
            let outcome = await ShortcutsLibrary.run(name, input: nil)
            lastMessage = outcome.ok ? nil : String(localized: "“\(name)” didn't run: \(outcome.error)")
        }
    }
}
