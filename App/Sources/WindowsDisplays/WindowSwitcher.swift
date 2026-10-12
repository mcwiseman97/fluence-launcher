import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

/// One window in the switcher.
struct SwitchWindow: Identifiable, Hashable {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let title: String
    let frame: CGRect
    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

@MainActor
@Observable
final class SwitcherModel {
    private(set) var windows: [SwitchWindow] = []
    private(set) var thumbnails: [CGWindowID: NSImage] = [:]
    var query = ""
    var selection = 0
    var close: () -> Void = {}

    var filtered: [SwitchWindow] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return windows }
        return windows.filter { $0.app.lowercased().contains(needle) || $0.title.lowercased().contains(needle) }
    }

    func load() {
        windows = WindowSwitcher.currentWindows()
        // Start on the second window, the one you were just in, like ⌘Tab.
        selection = windows.count > 1 ? 1 : 0
        guard ScreenGrabber.hasPermission else { return }
        let ids = windows.prefix(18).map(\.id)
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            for id in ids {
                guard let window = content.windows.first(where: { $0.windowID == id }) else { continue }
                let config = SCStreamConfiguration()
                let scale = min(1, 360 / max(window.frame.width, 1))
                config.width = max(1, Int(window.frame.width * scale * 2))
                config.height = max(1, Int(window.frame.height * scale * 2))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) {
                    thumbnails[id] = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
                }
            }
        }
    }
}

/// A panel listing every open window, with previews: type to filter, arrows to move, Return to jump.
@MainActor
final class WindowSwitcher {
    static let shared = WindowSwitcher()
    private var panel: TextActionsPanel?
    private var model: SwitcherModel?

    /// Every ordinary window on this desktop, front to back.
    static func currentWindows() -> [SwitchWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let own = ProcessInfo.processInfo.processIdentifier
        var result: [SwitchWindow] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"], w > 80, h > 60 else { continue }
            let app = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""
            result.append(SwitchWindow(id: number, pid: pid, app: app, title: title, frame: CGRect(x: x, y: mainHeight - y - h, width: w, height: h)))
        }
        return result
    }

    func toggle() {
        if panel != nil { close(); return }
        let model = SwitcherModel()
        model.close = { [weak self] in self?.close() }
        model.load()
        guard !model.windows.isEmpty else { NSSound.beep(); return }
        self.model = model
        let view = SwitcherView(model: model, choose: { [weak self] window in self?.activate(window) }, dismiss: { [weak self] in self?.close() })
        let panel = TextActionsPanel(canBecomeKey: true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        let width = min(1100, (NSScreen.main?.visibleFrame.width ?? 1200) - 80)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 460)
        panel.contentView = host
        panel.setContentSize(NSSize(width: width, height: 460))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.frame.midX - width / 2, y: screen.frame.midY - 230))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        model = nil
    }

    /// Raises one window and brings its app forward.
    func activate(_ window: SwitchWindow) {
        close()
        let app = NSRunningApplication(processIdentifier: window.pid)
        let axApp = AXUIElementCreateApplication(window.pid)
        var list: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success, let windows = list as? [AXUIElement] {
            // Match by position and size, which is what the window list and Accessibility share.
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            for element in windows {
                var p: CFTypeRef?, s: CFTypeRef?
                var pos = CGPoint.zero, size = CGSize.zero
                guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
                      AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success,
                      AXValueGetValue(p as! AXValue, .cgPoint, &pos), AXValueGetValue(s as! AXValue, .cgSize, &size) else { continue }
                let appKitY = mainHeight - pos.y - size.height
                if abs(pos.x - window.frame.minX) < 3, abs(appKitY - window.frame.minY) < 3, abs(size.width - window.frame.width) < 3 {
                    AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
                    break
                }
            }
        }
        app?.activate()
    }
}

struct SwitcherView: View {
    @State var model: SwitcherModel
    let choose: (SwitchWindow) -> Void
    let dismiss: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let list = model.filtered
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Switch to a window", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 16))
                    .focused($focused)
                    .onSubmit { if list.indices.contains(model.selection) { choose(list[model.selection]) } }
                    .onKeyPress(.rightArrow) { move(1, list.count) }
                    .onKeyPress(.leftArrow) { move(-1, list.count) }
                    .onKeyPress(.downArrow) { move(4, list.count) }
                    .onKeyPress(.upArrow) { move(-4, list.count) }
                    .onKeyPress(.tab) { move(1, list.count) }
                    .accessibilityIdentifier("switcher-search")
                Text("\(list.count) window\(list.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).frame(height: 42)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, window in
                        card(window, selected: index == model.selection)
                            .onTapGesture { choose(window) }
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.never)
            .overlay { if list.isEmpty { Text("No matching windows").foregroundStyle(.secondary) } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 24) }
        .preferredColorScheme(.dark)
        .onAppear { focused = true }
        .onChange(of: model.query) { _, _ in model.selection = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window switcher")
    }

    private func move(_ delta: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        model.selection = min(max(model.selection + delta, 0), count - 1)
        return .handled
    }

    private func card(_ window: SwitchWindow, selected: Bool) -> some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.35))
                if let image = model.thumbnails[window.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(4)
                } else if let icon = window.icon {
                    Image(nsImage: icon).resizable().frame(width: 48, height: 48).opacity(0.8)
                }
            }
            .frame(height: 130)
            HStack(spacing: 6) {
                if let icon = window.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(window.title.isEmpty ? window.app : window.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if !window.title.isEmpty { Text(window.app).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.white.opacity(0.16) : Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(selected ? 0.5 : 0), lineWidth: 1.5))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.app), \(window.title)")
        .accessibilityIdentifier("switcher-\(window.id)")
    }
}

extension LauncherTool {
    @MainActor static let windowSwitcher = LauncherTool(
        id: "window-switcher", title: "Window Switcher", summary: "Every open window with a preview, to jump to one",
        symbol: "square.on.square", tint: .gray,
        keywords: ["switch window", "windows", "alt tab", "alttab", "switcher", "find window"],
        hasSettingsPage: true,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { WindowSwitcher.shared.toggle() },
        options: { AnyView(WindowSwitcherOptions()) }
    )
}

struct WindowSwitcherOptions: View {
    var body: some View {
        Section {
            LabeledContent("Open the switcher") { ShortcutRecorder(id: ShortcutStore.toolKey("window-switcher")) }
        } header: { Text("Shortcut") } footer: {
            Text("Press the shortcut (⌥Tab works well; ⌘Tab belongs to macOS) to see every window with a preview. Type to filter, arrows to move, Return to jump. Previews need Screen Recording access, the same one the screenshot tool uses.")
        }
    }
}
