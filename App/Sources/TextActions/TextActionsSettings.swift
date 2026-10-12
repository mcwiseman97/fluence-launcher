import Foundation

enum TextActionsSettings {
    static let barKey = "textActionsBar"
    static let excludedKey = "textActionsExcluded"
    static let currenciesKey = "textActionsCurrencies"
    static let keepResultKey = "textActionsKeepResult"
    static let autocorrectKey = "textActionsAutocorrect"
    static let barSecondsKey = "textActionsBarSeconds"

    /// The action bar appears on its own when text is selected.
    static var barEnabled: Bool { UserDefaults.standard.object(forKey: barKey) as? Bool ?? true }
    static var keepResult: Bool { UserDefaults.standard.object(forKey: keepResultKey) as? Bool ?? true }
    static var autocorrect: Bool { UserDefaults.standard.bool(forKey: autocorrectKey) }
    static var barSeconds: Double {
        let value = UserDefaults.standard.double(forKey: barSecondsKey)
        return value > 0 ? value : 8
    }
    static var excluded: Set<String> {
        let stored = UserDefaults.standard.stringArray(forKey: excludedKey)
        return Set(stored ?? defaultExcluded)
    }

    /// Terminals and code editors: selecting text there is constant and the bar would only be in the way.
    static let defaultExcluded = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.jetbrains.intellij", "com.sublimetext.4",
    ]
}
