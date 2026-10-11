import Foundation

/// Whether macOS's own Spotlight shortcut (⌘Space) is switched on. Read-only: Fluence never changes system shortcuts.
enum SpotlightShortcut {
    static var isEnabled: Bool {
        guard let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any],
              let entry = all["64"] as? [String: Any] else { return true }   // never customised: on by default
        if let enabled = entry["enabled"] as? Bool { return enabled }
        if let enabled = entry["enabled"] as? Int { return enabled != 0 }
        return true
    }
}
