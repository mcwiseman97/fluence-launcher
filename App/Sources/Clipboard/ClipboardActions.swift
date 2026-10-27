import AppKit
import FluenceData
import FluenceTools
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Actions (shared by the screens' keys, the cards' menus and the launcher's ⌘K menu)

@MainActor
enum ClipboardActions {
    /// Marks what Fluence itself puts on the pasteboard, so the watcher doesn't record it again (a color pasted in a
    /// new format would otherwise become a second history item).
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func entry(_ id: UUID) -> ClipboardEntry? {
        guard let context = ClipboardMonitor.shared.context else { return nil }
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Puts the item back on the pasteboard: a picture as a picture, files as the files themselves, a color in the
    /// chosen format. Returns false when there was nothing to put (a file that has since been deleted).
    @discardableResult
    static func copyBack(_ entry: ClipboardEntry, transform: TextTransform? = nil, colorFormat: ColorFormat? = nil) -> Bool {
        let pasteboard = NSPasteboard.general
        switch entry.kind {
        case "image":
            guard let data = Thumbnails.data(for: entry.id) else { return false }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
        case "files":
            let urls = entry.filePaths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return false }
            pasteboard.clearContents()
            pasteboard.writeObjects(urls as [NSURL])
        default:
            guard let text = entry.text else { return false }
            pasteboard.clearContents()
            pasteboard.setString(string(for: entry, text: text, transform: transform, colorFormat: colorFormat), forType: .string)
        }
        pasteboard.setData(Data(), forType: transientType)
        return true
    }

    /// The text an item stands for once a transform or color format is applied.
    static func string(for entry: ClipboardEntry, text: String? = nil, transform: TextTransform? = nil, colorFormat: ColorFormat? = nil) -> String {
        let text = text ?? entry.text ?? ""
        if entry.clipCategory == .color, let color = ColorParser.parse(text) {
            return (colorFormat ?? ClipboardMonitor.shared.defaultColorFormat).string(for: color)
        }
        return transform?.apply(text) ?? text
    }

    /// Copies the item back and sends ⌘V to the app in front. Sending a keystroke needs Accessibility access;
    /// without it the item is only copied.
    @discardableResult
    static func paste(_ entry: ClipboardEntry, colorFormat: ColorFormat? = nil) -> Bool {
        guard copyBack(entry, colorFormat: colorFormat) else { return false }
        return sendPasteKeystroke()
    }

    /// From the clipboard's own window: copies, gives the keyboard back to the app that was in front, then pastes.
    @discardableResult
    static func pasteFromWindow(_ entry: ClipboardEntry, colorFormat: ColorFormat? = nil, window: NSWindow?) -> Bool {
        guard copyBack(entry, colorFormat: colorFormat) else { return false }
        window?.close()
        NSApp.hide(nil)
        return sendPasteKeystroke(after: 0.35)
    }

    /// Sends ⌘V to the app in front, once Accessibility access is granted.
    @discardableResult
    static func sendPasteKeystroke(after delay: Double = 0.2) -> Bool {
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)   // V
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
        return true
    }

    static func togglePin(_ entry: ClipboardEntry) {
        guard let context = ClipboardMonitor.shared.context else { return }
        try? ClipboardStore(context: context).togglePin(entry)
    }

    static func delete(_ entry: ClipboardEntry) {
        guard let context = ClipboardMonitor.shared.context else { return }
        try? ClipboardStore(context: context).delete(entry)
    }

    /// Deletes every unpinned item in one column.
    static func clear(_ category: ClipCategory) {
        guard let context = ClipboardMonitor.shared.context else { return }
        let raw = category.rawValue
        let doomed = (try? context.fetch(FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.category == raw && !$0.isPinned }))) ?? []
        for entry in doomed { context.delete(entry) }
        try? context.save()
    }

    static func open(_ entry: ClipboardEntry) {
        switch entry.clipCategory {
        case .link:
            if let first = entry.text?.split(whereSeparator: \.isNewline).first, let url = URL(string: String(first)) { NSWorkspace.shared.open(url) }
        case .file, .media:
            let urls = entry.filePaths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty { urls.forEach { NSWorkspace.shared.open($0) } }
            else if let data = Thumbnails.data(for: entry.id), let url = ClipboardDragFiles.write(data, name: "Clipboard Image.png", id: entry.id) { NSWorkspace.shared.open(url) }
        default: break
        }
    }

    static func reveal(_ entry: ClipboardEntry) {
        let urls = entry.filePaths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    static func copyPaths(_ entry: ClipboardEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.filePaths.joined(separator: "\n"), forType: .string)
        NSPasteboard.general.setData(Data(), forType: transientType)
    }

    private static let menuColorFormats: [ColorFormat] = [.hex, .rgb, .hsl, .hsb, .oklch, .cmyk, .swiftUI, .uiColorRGB, .cssVariable]

    /// The ⌘K menu for a clipboard item.
    static func menu(for entry: ClipboardEntry) -> [MenuAction] {
        var actions = [
            MenuAction(id: "copy", title: "Copy", symbol: "doc.on.doc", chip: "↩"),
            MenuAction(id: "paste", title: "Paste to Front App", symbol: "arrow.down.doc", chip: "⌘↩",
                       shortcut: KeyboardShortcut(.return, modifiers: .command)),
            MenuAction(id: "pin", title: entry.isPinned ? "Unpin" : "Pin", symbol: entry.isPinned ? "pin.slash" : "pin", chip: "⌘P",
                       shortcut: KeyboardShortcut("p", modifiers: .command)),
        ]
        switch entry.clipCategory {
        case .link:
            actions.append(MenuAction(id: "open", title: "Open in Browser", symbol: "safari", chip: ""))
        case .file, .media:
            if !entry.filePaths.isEmpty {
                actions += [MenuAction(id: "open", title: "Open", symbol: "arrow.up.forward.app", chip: ""),
                            MenuAction(id: "reveal", title: "Show in Finder", symbol: "folder", chip: ""),
                            MenuAction(id: "copypath", title: "Copy Path", symbol: "text.cursor", chip: "")]
            }
        case .color:
            actions += menuColorFormats.map { MenuAction(id: "color:" + $0.rawValue, title: "Copy as " + $0.title, symbol: "paintpalette", chip: "") }
        case .text, .code:
            actions += [TextTransform.uppercase, .lowercase, .titleCase, .trimmed, .singleLine, .camelCase, .snakeCase].map {
                MenuAction(id: "transform:" + $0.rawValue, title: "Copy as " + $0.rawValue, symbol: "textformat", chip: "")
            }
        }
        actions.append(MenuAction(id: "delete", title: "Delete", symbol: "trash", chip: "⌘⌫", isDestructive: true,
                                  shortcut: KeyboardShortcut(.delete, modifiers: .command)))
        return actions
    }

    static func run(_ actionID: String, on id: UUID, dismiss: () -> Void) {
        guard let entry = entry(id) else { return }
        switch actionID {
        case "copy": if copyBack(entry) { dismiss() } else { NSSound.beep() }
        case "paste": _ = paste(entry); dismiss()
        case "pin": togglePin(entry)
        case "delete": delete(entry)
        case "open": open(entry); dismiss()
        case "reveal": reveal(entry); dismiss()
        case "copypath": copyPaths(entry); dismiss()
        default:
            if actionID.hasPrefix("transform:"), let transform = TextTransform(rawValue: String(actionID.dropFirst(10))) {
                copyBack(entry, transform: transform)
                dismiss()
            } else if actionID.hasPrefix("color:"), let format = ColorFormat(rawValue: String(actionID.dropFirst(6))) {
                copyBack(entry, colorFormat: format)
                dismiss()
            }
        }
    }
}

// MARK: - Dragging out

/// Files made for dragging a picture out of the history. They live in a private temporary folder that is emptied
/// when the history closes.
@MainActor
enum ClipboardDragFiles {
    private static var folder: URL?

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    static func write(_ data: Data, name: String, id: UUID) -> URL? {
        if folder == nil {
            let new = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceClipboardDrag-\(UUID().uuidString)")
            do { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
            folder = new
        }
        guard let folder else { return nil }
        let directory = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        do { try data.write(to: file, options: .atomic) } catch { return nil }
        return file
    }

    /// What an app receives when the item is dropped on it: the files themselves, a picture as a file, a link as a
    /// link, anything else as text.
    static func writers(for entry: ClipboardEntry) -> [NSPasteboardWriting] {
        switch entry.kind {
        case "image":
            guard let data = Thumbnails.data(for: entry.id), let url = write(data, name: "Clipboard Image.png", id: entry.id) else { return [] }
            return [url as NSURL]
        case "files":
            return entry.filePaths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) as NSURL }
        default:
            let text = ClipboardActions.string(for: entry)
            if entry.clipCategory == .link, let first = text.split(whereSeparator: \.isNewline).first, let url = URL(string: String(first)) { return [url as NSURL] }
            return [text as NSString]
        }
    }

    /// The small picture that travels with the pointer: a thumbnail, an icon, or the first line on a chip.
    static func dragImage(for entry: ClipboardEntry) -> NSImage {
        if entry.kind == "image", let image = Thumbnails.image(for: entry, side: 96) { return image }
        if entry.kind == "files", let path = entry.filePaths.first { return FileThumbnails.icon(for: path) }
        let text = String(ClipboardActions.string(for: entry).split(whereSeparator: \.isNewline).first?.prefix(48) ?? "")
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor]
        let size = (text as NSString).size(withAttributes: attributes)
        let swatch: CGFloat = entry.clipCategory == .color ? 18 : 0
        let image = NSImage(size: NSSize(width: size.width + 24 + swatch, height: 28))
        image.lockFocus()
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: image.size), xRadius: 9, yRadius: 9).fill()
        if swatch > 0, let hex = entry.colorHex, let color = ColorParser.parse(hex) {
            NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: color.a).setFill()
            NSBezierPath(roundedRect: NSRect(x: 8, y: 5, width: 18, height: 18), xRadius: 5, yRadius: 5).fill()
        }
        (text as NSString).draw(at: NSPoint(x: 12 + swatch, y: (28 - size.height) / 2), withAttributes: attributes)
        image.unlockFocus()
        return image
    }
}
