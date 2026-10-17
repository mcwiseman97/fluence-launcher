import AppKit
import ApplicationServices
import SwiftUI

/// A named arrangement of every app's windows: which window of which app sits where, saved from what is on screen
/// now and put back later. Applying one remembers where everything was, so one step undoes it.
struct SavedWindowLayout: Codable, Identifiable, Equatable {
    struct Entry: Codable, Equatable {
        var bundleID: String
        var title: String
        /// Accessibility coordinates: origin at the top left of the primary display.
        var x: Double, y: Double, width: Double, height: Double
    }
    var id = UUID()
    var name: String
    var date = Date()
    var entries: [Entry]
}

@MainActor
@Observable
final class WindowLayoutStore {
    static let shared = WindowLayoutStore()

    private(set) var layouts: [SavedWindowLayout] = []
    /// Where windows were just before the last layout was applied.
    private(set) var undoCount = 0
    @ObservationIgnored private var undoSnapshot: [(window: AXUIElement, frame: CGRect)] = []
    private(set) var message: String?

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Fluence Launcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("window-layouts.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([SavedWindowLayout].self, from: data) { layouts = saved }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(layouts) else { return }
        try? data.write(to: Self.file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }

    func layout(_ id: UUID) -> SavedWindowLayout? { layouts.first { $0.id == id } }

    // MARK: Reading windows

    private struct Live { var bundleID: String; var title: String; var frame: CGRect; var element: AXUIElement }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func flag(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) == true
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        var position = CGPoint.zero, size = CGSize.zero
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &p) == .success, let p,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &s) == .success, let s,
              AXValueGetValue(p as! AXValue, .cgPoint, &position), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Every ordinary, visible window of every regular app (not this one, not minimized or full screen).
    private func liveWindows() -> [Live] {
        var found: [Live] = []
        let own = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != own && !app.isTerminated {
            guard let bundleID = app.bundleIdentifier else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.4)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] else { continue }
            for window in windows {
                guard string(window, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                      !flag(window, kAXMinimizedAttribute), !flag(window, "AXFullScreen"), let rect = frame(of: window),
                      rect.width >= 80, rect.height >= 60 else { continue }
                found.append(Live(bundleID: bundleID, title: string(window, kAXTitleAttribute) ?? "", frame: rect, element: window))
            }
        }
        return found
    }

    private func place(_ window: AXUIElement, to rect: CGRect) {
        var origin = rect.origin, size = rect.size
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
        if let v = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v) }
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
    }

    /// Keeps a window reachable when a display from the saved arrangement isn't connected: it moves onto the main display.
    private func reachable(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let areas = NSScreen.screens.map { CGRect(x: $0.visibleFrame.minX, y: primaryHeight - $0.visibleFrame.maxY, width: $0.visibleFrame.width, height: $0.visibleFrame.height) }
        if areas.contains(where: { $0.intersection(rect).width >= 60 && $0.intersection(rect).height >= 40 }) { return rect }
        guard let main = areas.first else { return rect }
        var moved = rect
        moved.size.width = min(rect.width, main.width)
        moved.size.height = min(rect.height, main.height)
        moved.origin = CGPoint(x: main.minX + 40, y: main.minY + 40)
        return moved
    }

    // MARK: Saving and applying

    @discardableResult
    func saveCurrent(named name: String) -> Bool {
        guard AXIsProcessTrusted() else { message = String(localized: "Allow Fluence Launcher under Privacy & Security → Accessibility first."); return false }
        let entries = liveWindows().map { SavedWindowLayout.Entry(bundleID: $0.bundleID, title: $0.title, x: $0.frame.minX, y: $0.frame.minY,
                                                                  width: $0.frame.width, height: $0.frame.height) }
        guard !entries.isEmpty else { message = String(localized: "There are no windows to save."); return false }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = clean.isEmpty ? String(localized: "Layout \(layouts.count + 1)") : String(clean.prefix(60))
        if let index = layouts.firstIndex(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) {
            layouts[index].entries = entries
            layouts[index].date = Date()
        } else {
            layouts.append(SavedWindowLayout(name: title, entries: entries))
        }
        save()
        message = String(localized: "Saved “\(title)” with \(entries.count) windows.")
        return true
    }

    func delete(_ id: UUID) {
        layouts.removeAll { $0.id == id }
        save()
    }

    /// Moves windows to where the layout has them. Each window is matched by app and title; an app with several windows
    /// the title doesn't tell apart is matched in order. Returns how many moved.
    @discardableResult
    func apply(_ id: UUID) -> Int {
        guard AXIsProcessTrusted() else { message = String(localized: "Allow Fluence Launcher under Privacy & Security → Accessibility first."); return 0 }
        guard let layout = layout(id) else { return 0 }
        var live = liveWindows()
        var snapshot: [(AXUIElement, CGRect)] = []
        var moved = 0
        for entry in layout.entries {
            let candidates = live.indices.filter { live[$0].bundleID == entry.bundleID }
            guard let index = candidates.first(where: { live[$0].title == entry.title }) ?? candidates.first else { continue }
            let window = live.remove(at: index)
            snapshot.append((window.element, window.frame))
            place(window.element, to: reachable(CGRect(x: entry.x, y: entry.y, width: entry.width, height: entry.height)))
            moved += 1
        }
        if moved > 0 {
            undoSnapshot = snapshot
            undoCount = moved
        }
        message = moved > 0 ? String(localized: "Arranged \(moved) windows as “\(layout.name)”.") : String(localized: "None of that layout's windows are open.")
        return moved
    }

    /// Puts the windows the last layout moved back where they were.
    func undo() {
        for (window, frame) in undoSnapshot { place(window, to: reachable(frame)) }
        message = undoSnapshot.isEmpty ? nil : String(localized: "Put \(undoSnapshot.count) windows back.")
        undoSnapshot = []
        undoCount = 0
    }
}

struct WindowLayoutsScreen: View {
    let dismiss: () -> Void
    private let store = WindowLayoutStore.shared

    var body: some View {
        ItemListScreen(prompt: "Name a layout to save the current windows, or pick one to restore", empty: "", leading: "Restore on ↩") { query in
            let name = query.trimmingCharacters(in: .whitespaces)
            var rows: [ToolItem] = []
            if name.lowercased().hasPrefix("delete ") {
                let target = String(name.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                for layout in store.layouts where target.isEmpty || layout.name.localizedCaseInsensitiveContains(target) {
                    rows.append(ToolItem(id: "del-" + layout.id.uuidString, title: "Delete “\(layout.name)”", subtitle: "↩ removes this saved layout",
                                         icon: .symbol("trash")) { store.delete(layout.id) })
                }
                return rows
            }
            if !name.isEmpty {
                rows.append(ToolItem(id: "save", title: "Save current windows as “\(name)”", subtitle: "Remembers where every window is now",
                                     icon: .symbol("square.and.arrow.down")) { if store.saveCurrent(named: name) { dismiss() } })
            } else {
                rows.append(ToolItem(id: "save-new", title: "Save current windows as a new layout", subtitle: "Type a name first, or press ↩ for a numbered one",
                                     icon: .symbol("square.and.arrow.down")) { if store.saveCurrent(named: "") { dismiss() } })
            }
            if store.undoCount > 0 {
                rows.append(ToolItem(id: "undo", title: "Undo the last layout", subtitle: "Puts \(store.undoCount) windows back where they were",
                                     icon: .symbol("arrow.uturn.backward")) { store.undo(); dismiss() })
            }
            for layout in store.layouts where name.isEmpty || layout.name.localizedCaseInsensitiveContains(name) {
                rows.append(ToolItem(id: layout.id.uuidString, title: layout.name,
                                     subtitle: "\(layout.entries.count) windows · saved \(layout.date.formatted(.relative(presentation: .named))) · type “delete” to remove",
                                     icon: .symbol("rectangle.3.group")) { store.apply(layout.id); dismiss() })
            }
            if let message = store.message { rows.append(ToolItem(id: "message", title: message, subtitle: nil, icon: .symbol("info.circle")) {}) }
            return rows
        }
    }
}

extension LauncherTool {
    @MainActor static let windowLayouts = LauncherTool(
        id: "window-layouts", title: "Window Layouts", summary: "Save where every window is, restore it later, undo in one step",
        symbol: "rectangle.3.group", tint: .mint, keywords: ["layout", "workspace", "arrange", "restore windows", "save windows", "window layout"],
        screen: { dismiss in AnyView(WindowLayoutsScreen(dismiss: dismiss)) }
    )
}
