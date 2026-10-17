import AppKit
import ApplicationServices
import Observation
import SwiftUI

/// Where windows go for a given set of displays. Remembers a layout for each combination (laptop alone, at the
/// desk, with a projector) and puts windows back when that combination returns.
struct SavedWindow: Codable, Hashable {
    var bundleID: String
    var title: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct SavedLayout: Codable, Identifiable, Hashable {
    var id: String          // the display setup signature
    var name: String
    var windows: [SavedWindow]
    var savedAt: Date
}

@MainActor
@Observable
final class DisplayLayouts {
    static let shared = DisplayLayouts()
    static let autoKey = "displayLayoutsAutoApply"
    private static let storeKey = "displayLayouts"

    private(set) var layouts: [SavedLayout] = []
    private(set) var message: String?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pending: DispatchWorkItem?

    var autoApply: Bool { UserDefaults.standard.bool(forKey: Self.autoKey) }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey),
           let decoded = try? JSONDecoder().decode([SavedLayout].self, from: data) { layouts = decoded }
    }

    // MARK: The display setup

    /// A stable description of the connected displays: each one's size and place, in order.
    static func signature() -> String {
        NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.frame.minX)),\(Int($0.frame.minY))" }
            .sorted().joined(separator: "|")
    }

    static func displayName() -> String {
        let names = NSScreen.screens.map(\.localizedName)
        return names.count == 1 ? names[0] : names.joined(separator: " + ")
    }

    var current: SavedLayout? { layouts.first { $0.id == Self.signature() } }

    // MARK: Saving and applying

    private static func windowsOnScreen() -> [(app: NSRunningApplication, element: AXUIElement, saved: SavedWindow)] {
        var out: [(NSRunningApplication, AXUIElement, SavedWindow)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier else { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            var list: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success,
                  let windows = list as? [AXUIElement] else { continue }
            for element in windows {
                var subrole: CFTypeRef?, minimized: CFTypeRef?, titleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
                guard (subrole as? String) == kAXStandardWindowSubrole as String else { continue }
                AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
                if (minimized as? Bool) == true { continue }
                AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
                var p: CFTypeRef?, s: CFTypeRef?
                var pos = CGPoint.zero, size = CGSize.zero
                guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
                      AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success,
                      AXValueGetValue(p as! AXValue, .cgPoint, &pos), AXValueGetValue(s as! AXValue, .cgSize, &size) else { continue }
                out.append((app, element, SavedWindow(bundleID: bundle, title: (titleRef as? String) ?? "", x: pos.x, y: pos.y,
                                                      width: size.width, height: size.height)))
            }
        }
        return out
    }

    func saveCurrent() {
        guard AXIsProcessTrusted() else { message = "Allow Accessibility access first."; return }
        let windows = Self.windowsOnScreen().map(\.saved)
        let layout = SavedLayout(id: Self.signature(), name: Self.displayName(), windows: windows, savedAt: Date())
        layouts.removeAll { $0.id == layout.id }
        layouts.insert(layout, at: 0)
        persist()
        message = "Saved \(windows.count) windows for \(layout.name)."
    }

    @discardableResult
    func applyCurrent(quietly: Bool = false) -> Int {
        guard AXIsProcessTrusted() else { if !quietly { message = "Allow Accessibility access first." }; return 0 }
        guard let layout = current else { if !quietly { message = "Nothing saved for this display setup yet." }; return 0 }
        var remaining = layout.windows
        var moved = 0
        for item in Self.windowsOnScreen() {
            // Prefer the saved window with the same app and title, else any saved one for that app.
            guard let index = remaining.firstIndex(where: { $0.bundleID == item.saved.bundleID && $0.title == item.saved.title })
                    ?? remaining.firstIndex(where: { $0.bundleID == item.saved.bundleID }) else { continue }
            let target = remaining.remove(at: index)
            var size = CGSize(width: target.width, height: target.height)
            var origin = CGPoint(x: target.x, y: target.y)
            if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(item.element, kAXSizeAttribute as CFString, v) }
            if let v = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(item.element, kAXPositionAttribute as CFString, v) }
            if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(item.element, kAXSizeAttribute as CFString, v) }
            moved += 1
        }
        if !quietly { message = "Put \(moved) windows back for \(layout.name)." }
        return moved
    }

    func delete(_ id: String) {
        layouts.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(layouts) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
    }

    // MARK: Watching for changes

    func sync() {
        if autoApply, observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                              object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DisplayLayouts.shared.displaysChanged() }
            }
        } else if !autoApply, let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    private func displaysChanged() {
        pending?.cancel()
        // macOS sends several notifications while a display settles; wait for it to be still, and let apps move first.
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { _ = self?.applyCurrent(quietly: true) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
}

struct DisplayLayoutsSection: View {
    @State private var model = DisplayLayouts.shared
    @AppStorage(DisplayLayouts.autoKey) private var auto = false

    var body: some View {
        Section {
            LabeledContent("This setup") {
                Text(DisplayLayouts.displayName()).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Spacer()
                Button("Save Layout for This Setup") { model.saveCurrent() }
                    .accessibilityIdentifier("layouts-save")
                Button("Apply Saved Layout") { model.applyCurrent() }
                    .disabled(model.current == nil)
                    .accessibilityIdentifier("layouts-apply")
            }
            Toggle("Put windows back when displays are plugged in or removed", isOn: $auto)
                .onChange(of: auto) { _, _ in model.sync() }
                .accessibilityIdentifier("layouts-auto")
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            ForEach(model.layouts) { layout in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(layout.name)
                        Text("\(layout.windows.count) windows · saved \(layout.savedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if layout.id == DisplayLayouts.signature() { Text("Current").font(.caption).foregroundStyle(.secondary) }
                    Button { model.delete(layout.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).accessibilityLabel("Delete layout for \(layout.name)")
                }
            }
        } header: { Text("Saved layouts per display setup") } footer: {
            Text("Arrange your windows, then save. Each combination of displays (laptop alone, at the desk, with a projector) keeps its own layout. With the switch on, windows move back by themselves when that combination returns.")
        }
    }
}
