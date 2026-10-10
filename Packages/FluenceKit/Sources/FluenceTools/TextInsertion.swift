import Foundation

/// Decides whether a picked emoji or snippet should be pasted into the app in front or only copied.
public enum InsertionPlanner {
    public enum Plan: Equatable, Sendable { case paste, copyOnly }

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Whether the focused element can take typed text. Password fields are excluded on purpose.
    public static func acceptsText(role: String?, subrole: String?, hasSelectedTextRange: Bool) -> Bool {
        if subrole == "AXSecureTextField" { return false }
        if let role, textRoles.contains(role) { return true }
        return hasSelectedTextRange
    }

    /// Paste only when the user wants it, the app is allowed to send keystrokes, and a text field has the cursor.
    public static func plan(pastingEnabled: Bool, accessibilityGranted: Bool, textFieldFocused: Bool) -> Plan {
        pastingEnabled && accessibilityGranted && textFieldFocused ? .paste : .copyOnly
    }
}
