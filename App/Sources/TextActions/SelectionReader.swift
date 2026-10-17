import AppKit
import ApplicationServices
import FluenceTools

/// What is selected in the app in front, and how to put text back.
struct SelectedText {
    var text: String
    /// Where the selection is on screen (AppKit coordinates), when the app says.
    var bounds: NSRect?
    /// A text field the selection sits in: the result can replace it.
    var canReplace: Bool
    var appName: String
    var bundleID: String?
    var pid: pid_t
}

@MainActor
enum SelectionReader {
    /// Reads the selection through Accessibility. With `copyFallback`, apps that don't expose it are asked to copy
    /// it instead (the clipboard is put back afterwards).
    static func read(copyFallback: Bool = false) async -> SelectedText? {
        if let found = readNow() { return found }
        return await fallback(copyFallback)
    }

    /// The part of `read` that needs no waiting: the selection as Accessibility reports it, or nil.
    static func readNow() -> SelectedText? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let value = focused else { return nil }
        let element = value as! AXUIElement
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == ProcessInfo.processInfo.processIdentifier { return nil }

        func string(_ attribute: String) -> String? {
            var ref: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success ? ref as? String : nil
        }
        if string(kAXSubroleAttribute as String) == "AXSecureTextField" { return nil }

        guard let text = string(kAXSelectedTextAttribute as String), !text.isEmpty else { return nil }

        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        let role = string(kAXRoleAttribute as String)
        let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        let canReplace = settable.boolValue || (role.map(editableRoles.contains) ?? false)

        let app = NSRunningApplication(processIdentifier: pid)
        return SelectedText(text: text, bounds: bounds(of: element), canReplace: canReplace,
                            appName: app?.localizedName ?? "", bundleID: app?.bundleIdentifier, pid: pid)
    }

    private static func bounds(of element: AXUIElement) -> NSRect? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let range else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &value) == .success,
              let value else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Asks the app in front to copy its selection, reads it, and restores the clipboard.
    private static func fallback(_ allowed: Bool) async -> SelectedText? {
        guard allowed, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pasteboard = NSPasteboard.general
        let saved = Clipboard.snapshot(pasteboard)
        let before = pasteboard.changeCount
        pasteboard.clearContents()
        let marker = pasteboard.changeCount
        Keys.post(keyCode: 8, flags: .maskCommand)   // C
        var text: String?
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(25))
            if pasteboard.changeCount != marker, let copied = pasteboard.string(forType: .string), !copied.isEmpty { text = copied; break }
        }
        Clipboard.restore(saved, to: pasteboard)
        _ = before
        guard let text else { return nil }
        // The element itself isn't known on this path, so whether it can take a replacement is a guess from the app.
        let mouse = NSEvent.mouseLocation
        return SelectedText(text: text, bounds: NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1), canReplace: true,
                            appName: app.localizedName ?? "", bundleID: app.bundleIdentifier, pid: app.processIdentifier)
    }
}

enum Keys {
    static func post(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}

enum Clipboard {
    typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    static func snapshot(_ pasteboard: NSPasteboard) -> Snapshot {
        (pasteboard.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }

    static func restore(_ saved: Snapshot, to pasteboard: NSPasteboard) {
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
