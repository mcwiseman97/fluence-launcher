import AppKit
import FluenceTools

/// Delivers text to wherever the user was: pasted into a focused text field of the app in
/// front, or simply copied when nothing there takes text.
@MainActor
enum TextInsertion {
    static let defaultsKey = "pasteIntoFrontApp"

    static var pastingEnabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// True when the cursor is in a text field of another app (never a password field).
    static func focusedElementAcceptsText() -> Bool {
        guard isTrusted else { return false }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let value = focused else { return false }
        let element = value as! AXUIElement
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success, pid == ProcessInfo.processInfo.processIdentifier { return false }

        func string(_ attribute: String) -> String? {
            var ref: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success ? ref as? String : nil
        }
        var range: CFTypeRef?
        let hasRange = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success
        return InsertionPlanner.acceptsText(role: string(kAXRoleAttribute), subrole: string(kAXSubroleAttribute), hasSelectedTextRange: hasRange)
    }

    /// What the next `deliver` would do, for the hint in the picker.
    static var currentPlan: InsertionPlanner.Plan {
        InsertionPlanner.plan(pastingEnabled: pastingEnabled, accessibilityGranted: isTrusted, textFieldFocused: focusedElementAcceptsText())
    }

    static func deliver(_ text: String, dismiss: () -> Void) {
        let pasteboard = NSPasteboard.general
        switch currentPlan {
        case .copyOnly:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            dismiss()
        case .paste:
            // Borrow the clipboard for the paste, then give it back so nothing you copied is lost.
            let saved = snapshot(of: pasteboard)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            let ours = pasteboard.changeCount
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let source = CGEventSource(stateID: .combinedSessionState)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)   // V
                    event?.flags = .maskCommand
                    event?.post(tap: .cghidEventTap)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                // Restore only if nothing else was copied in the meantime.
                guard pasteboard.changeCount == ours else { return }
                restore(saved, to: pasteboard)
            }
        }
    }

    private static func snapshot(of pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }

    private static func restore(_ saved: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
