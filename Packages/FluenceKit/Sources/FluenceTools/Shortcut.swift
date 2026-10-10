import Foundation

/// A keyboard shortcut, independent of AppKit so the rules can be tested.
public struct Shortcut: Codable, Hashable, Sendable {
    /// Virtual key code (Carbon / NSEvent `keyCode`).
    public var keyCode: UInt32
    /// Bit set of `Modifier`.
    public var modifiers: UInt32

    public struct Modifier: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let command = Modifier(rawValue: 1)
        public static let option = Modifier(rawValue: 2)
        public static let control = Modifier(rawValue: 4)
        public static let shift = Modifier(rawValue: 8)
    }

    public init(keyCode: UInt32, modifiers: Modifier) {
        self.keyCode = keyCode
        self.modifiers = modifiers.rawValue
    }

    public var modifierSet: Modifier { Modifier(rawValue: modifiers) }

    /// For example "⌃⌥D".
    public var display: String {
        var text = ""
        let set = modifierSet
        if set.contains(.control) { text += "⌃" }
        if set.contains(.option) { text += "⌥" }
        if set.contains(.shift) { text += "⇧" }
        if set.contains(.command) { text += "⌘" }
        return text + KeyNames.name(for: keyCode)
    }

    public static let optionSpace = Shortcut(keyCode: 49, modifiers: [.option])
}

public enum KeyNames {
    private static let names: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 50: "`", 36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
    public static func name(for keyCode: UInt32) -> String { names[keyCode] ?? "Key \(keyCode)" }
    public static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
}

public enum ShortcutIssue: Equatable, Sendable {
    /// The shortcut can't work as a global one, with the reason.
    case invalid(String)
    /// macOS or a common app already uses it.
    case reserved(String)
    /// Another Fluence shortcut has it.
    case assigned(to: String)

    public var message: String {
        switch self {
        case .invalid(let reason): reason
        case .reserved(let owner): "\(owner) already uses this shortcut."
        case .assigned(let title): "Already used for “\(title)”."
        }
    }
}

public enum ShortcutRules {
    /// Why a shortcut can't be a global hotkey, or nil if it can.
    public static func validate(_ shortcut: Shortcut) -> ShortcutIssue? {
        let set = shortcut.modifierSet
        if set.isEmpty && !KeyNames.functionKeys.contains(shortcut.keyCode) {
            return .invalid("Include ⌘, ⌥, ⌃ or ⇧ so it doesn't fire while you type.")
        }
        if set == [.shift] && !KeyNames.functionKeys.contains(shortcut.keyCode) {
            return .invalid("⇧ alone types capital letters. Add ⌘, ⌥ or ⌃.")
        }
        // ⌘ or ⌘⇧ with a letter or digit is an app shortcut (copy, paste, new window…).
        if (set == [.command] || set == [.command, .shift]), KeyNames.name(for: shortcut.keyCode).count == 1,
           KeyNames.name(for: shortcut.keyCode).first!.isLetter || KeyNames.name(for: shortcut.keyCode).first!.isNumber {
            return .invalid("⌘ with a letter is an app shortcut. Add ⌥ or ⌃.")
        }
        return nil
    }

    /// Shortcuts macOS itself owns.
    private static let reserved: [(Shortcut, String)] = [
        (Shortcut(keyCode: 49, modifiers: [.command]), "Spotlight"),
        (Shortcut(keyCode: 49, modifiers: [.command, .option]), "Finder search"),
        (Shortcut(keyCode: 49, modifiers: [.control]), "Input source switching"),
        (Shortcut(keyCode: 49, modifiers: [.control, .option]), "Input source switching"),
        (Shortcut(keyCode: 49, modifiers: [.control, .command]), "The Emoji & Symbols viewer"),
        (Shortcut(keyCode: 48, modifiers: [.command]), "The app switcher"),
        (Shortcut(keyCode: 48, modifiers: [.command, .shift]), "The app switcher"),
        (Shortcut(keyCode: 50, modifiers: [.command]), "Window switching"),
        (Shortcut(keyCode: 53, modifiers: [.command, .option]), "Force Quit"),
        (Shortcut(keyCode: 12, modifiers: [.control, .command]), "Lock Screen"),
        (Shortcut(keyCode: 12, modifiers: [.command, .shift]), "Log Out"),
        (Shortcut(keyCode: 20, modifiers: [.command, .shift]), "Screenshots"),
        (Shortcut(keyCode: 21, modifiers: [.command, .shift]), "Screenshots"),
        (Shortcut(keyCode: 23, modifiers: [.command, .shift]), "Screenshots"),
        (Shortcut(keyCode: 22, modifiers: [.command, .shift]), "Screenshots"),
        (Shortcut(keyCode: 2, modifiers: [.command, .option]), "Show or hide the Dock"),
        (Shortcut(keyCode: 3, modifiers: [.control, .command]), "Full screen"),
        (Shortcut(keyCode: 126, modifiers: [.control]), "Mission Control"),
        (Shortcut(keyCode: 125, modifiers: [.control]), "App Exposé"),
        (Shortcut(keyCode: 123, modifiers: [.control]), "Switching Spaces"),
        (Shortcut(keyCode: 124, modifiers: [.control]), "Switching Spaces"),
    ]

    /// The macOS feature using this shortcut, if any.
    public static func reservedOwner(of shortcut: Shortcut) -> String? {
        reserved.first { $0.0 == shortcut }?.1
    }
}

/// Which shortcut belongs to which feature, with conflict checks. Plain values: the app stores it.
public struct ShortcutMap: Codable, Equatable, Sendable {
    public var bindings: [String: Shortcut] = [:]
    public init(bindings: [String: Shortcut] = [:]) { self.bindings = bindings }

    /// The problem with giving `shortcut` to `id`, or nil if it's free.
    /// `titles` names features for the message.
    public func issue(for shortcut: Shortcut, assignedTo id: String, titles: [String: String]) -> ShortcutIssue? {
        if let invalid = ShortcutRules.validate(shortcut) { return invalid }
        if let owner = ShortcutRules.reservedOwner(of: shortcut) { return .reserved(owner) }
        if let other = bindings.first(where: { $0.key != id && $0.value == shortcut }) {
            return .assigned(to: titles[other.key] ?? other.key)
        }
        return nil
    }
}

/// Short names typed in the main list to reach a tool.
public enum AliasRules {
    public static func normalized(_ alias: String) -> String {
        alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Why `alias` can't be used for `id`, or nil if it can. `taken` maps every existing
    /// name or alias (lowercased) to the id of the feature that owns it; `titles` names those features.
    public static func problem(for alias: String, id: String, taken: [String: String], titles: [String: String] = [:]) -> String? {
        let name = normalized(alias)
        if name.isEmpty { return nil }
        if name.count > 24 { return "Use 24 characters or fewer." }
        if let owner = taken[name], owner != id { return "“\(alias)” already finds \(titles[owner] ?? owner)." }
        return nil
    }
}
