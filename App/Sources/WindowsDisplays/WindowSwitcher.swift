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
    /// Shown while ⌘ is held, as the ⌘Tab replacement: no search field, and the keys are read by the event tap.
    var held = false

    var filtered: [SwitchWindow] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return windows }
        return windows.filter { $0.app.lowercased().contains(needle) || $0.title.lowercased().contains(needle) }
    }

    /// Loads the windows on this desktop, or only one app's when `pid` is given.
    func load(only pid: pid_t? = nil, startOnSecond: Bool = true) {
        let all = WindowSwitcher.currentWindows()
        windows = pid.map { pid in all.filter { $0.pid == pid } } ?? all
        // Start on the second window, the one you were just in, like ⌘Tab.
        selection = startOnSecond && windows.count > 1 ? 1 : 0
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

    /// Takes a window out of the list after it has been closed or its app quit.
    func remove(where gone: (SwitchWindow) -> Bool) {
        windows.removeAll(where: gone)
        selection = min(selection, max(0, filtered.count - 1))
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

    // MARK: Held mode (the ⌘Tab replacement)

    /// True while the switcher is up in held mode, waiting for ⌘ to be let go.
    var isHeld: Bool { model?.held == true }

    /// Shows the switcher without taking the keyboard: the keys arrive through the ⌘Tab event tap.
    /// `pid` limits it to one app's windows, for ⌘`. Returns false when there is nothing to switch between.
    @discardableResult
    func showHeld(only pid: pid_t? = nil, backwards: Bool = false) -> Bool {
        close()
        let model = SwitcherModel()
        model.held = true
        model.close = { [weak self] in self?.close() }
        model.load(only: pid)
        guard !model.windows.isEmpty else { return false }
        if backwards { model.selection = model.windows.count - 1 }
        self.model = model
        let view = SwitcherView(model: model, choose: { [weak self] window in self?.activate(window) }, dismiss: { [weak self] in self?.close() })
        let panel = TextActionsPanel(canBecomeKey: false)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let columns = min(4, max(1, model.windows.count))
        let rows = min(3, Int((Double(model.windows.count) / 4).rounded(.up)))
        let width = min(CGFloat(columns) * 262 + 32, (screen?.frame.width ?? 1200) - 80)
        let height = CGFloat(rows) * 198 + 70
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.contentView = host
        panel.setContentSize(NSSize(width: width, height: height))
        if let screen { panel.setFrameOrigin(NSPoint(x: screen.frame.midX - width / 2, y: screen.frame.midY - height / 2)) }
        self.panel = panel
        panel.orderFrontRegardless()
        return true
    }

    func step(_ delta: Int) {
        guard let model, !model.filtered.isEmpty else { return }
        let count = model.filtered.count
        model.selection = ((model.selection + delta) % count + count) % count
    }

    /// ⌘ was let go: jump to the highlighted window.
    func commit() {
        guard let model else { return }
        let list = model.filtered
        if list.indices.contains(model.selection) { activate(list[model.selection]) } else { close() }
    }

    private var highlighted: SwitchWindow? {
        guard let model else { return nil }
        let list = model.filtered
        return list.indices.contains(model.selection) ? list[model.selection] : nil
    }

    func closeHighlighted() {
        guard let window = highlighted else { return }
        Self.closeWindow(window)
        model?.remove { $0.id == window.id }
        if model?.windows.isEmpty == true { close() }
    }

    func minimizeHighlighted() {
        guard let window = highlighted else { return }
        Self.minimizeWindow(window)
        model?.remove { $0.id == window.id }
        if model?.windows.isEmpty == true { close() }
    }

    func quitHighlighted() {
        guard let window = highlighted else { return }
        NSRunningApplication(processIdentifier: window.pid)?.terminate()
        model?.remove { $0.pid == window.pid }
        if model?.windows.isEmpty == true { close() }
    }

    // MARK: Acting on a window

    /// The accessibility element for a window from the window list, matched by position and size, which is what
    /// the two share.
    static func element(for window: SwitchWindow) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success, let windows = list as? [AXUIElement] else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        for element in windows {
            var p: CFTypeRef?, s: CFTypeRef?
            var pos = CGPoint.zero, size = CGSize.zero
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
                  AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success,
                  AXValueGetValue(p as! AXValue, .cgPoint, &pos), AXValueGetValue(s as! AXValue, .cgSize, &size) else { continue }
            let appKitY = mainHeight - pos.y - size.height
            if abs(pos.x - window.frame.minX) < 3, abs(appKitY - window.frame.minY) < 3, abs(size.width - window.frame.width) < 3 { return element }
        }
        return nil
    }

    static func closeWindow(_ window: SwitchWindow) {
        guard let element = element(for: window) else { return }
        var button: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success, let button,
           CFGetTypeID(button) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
    }

    static func minimizeWindow(_ window: SwitchWindow) {
        guard let element = element(for: window) else { return }
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    /// Raises one window and brings its app forward.
    func activate(_ window: SwitchWindow) {
        close()
        if let element = Self.element(for: window) {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        NSRunningApplication(processIdentifier: window.pid)?.activate()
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
            if model.held {
                HStack(spacing: 14) {
                    Text("⇥ Next").accessibilityLabel("Tab for the next window")
                    Text("⇧⇥ Previous")
                    Text("W Close")
                    Text("M Minimise")
                    Text("Q Quit App")
                    Text("esc Cancel")
                    Spacer(minLength: 0)
                    Text("\(list.count) window\(list.count == 1 ? "" : "s")")
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 6)
            } else {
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
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: min(4, max(1, model.held ? list.count : 4))), spacing: 12) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, window in
                            card(window, selected: index == model.selection)
                                .onTapGesture { choose(window) }
                                .id(window.id)
                        }
                    }
                    .padding(2)
                }
                .scrollIndicators(.never)
                // The highlighted window is always in view, however many rows there are.
                .onChange(of: model.selection) { _, new in
                    if list.indices.contains(new) { proxy.scrollTo(list[new].id) }
                }
            }
            .overlay { if list.isEmpty { Text("No matching windows").foregroundStyle(.secondary) } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 24) }
        .preferredColorScheme(.dark)
        .onAppear { focused = !model.held }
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
    @AppStorage(CommandTabService.enabledKey) private var replacesCommandTab = true
    @State private var service = CommandTabService.shared

    var body: some View {
        Section {
            Toggle("Use it in place of ⌘Tab", isOn: $replacesCommandTab)
                .accessibilityIdentifier("switcher-command-tab")
                .onChange(of: replacesCommandTab) { service.apply() }
            if replacesCommandTab {
                LabeledContent("Status") {
                    if service.isActive {
                        Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label("Needs Accessibility access; macOS's own ⌘Tab is in use", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                .accessibilityIdentifier("switcher-command-tab-status")
            }
        } header: { Text("⌘Tab") } footer: {
            Text("Hold ⌘ and press Tab to step through every window with a preview; let go of ⌘ to jump to it. ⇧Tab steps back, ⌘` shows only the front app's windows, and while ⌘ is held, W closes the highlighted window, M minimises it, Q quits its app and Esc cancels. Switched off, or without Accessibility access, ⌘Tab is macOS's own again.")
        }
        Section {
            LabeledContent("Open the switcher") { ShortcutRecorder(id: ShortcutStore.toolKey("window-switcher")) }
        } header: { Text("Shortcut") } footer: {
            Text("A separate shortcut opens the switcher with a search field: type to filter, arrows to move, Return to jump. Previews need Screen Recording access, the same one the screenshot tool uses.")
        }
    }
}

/// Takes ⌘Tab and ⌘` for the window switcher, with an event tap, and gives them back the moment it is switched
/// off or the tap can't be made.
@MainActor
@Observable
final class CommandTabService {
    static let shared = CommandTabService()
    static let enabledKey = "switcherReplacesCommandTab"

    private(set) var isActive = false
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?

    var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true) && ToolSettings.shared.isEnabled(.windowSwitcher)
    }

    /// Makes the tap match the setting. Safe to call at any time.
    func apply() {
        if isEnabled, AXIsProcessTrusted() {
            if tap == nil { start() }
        } else {
            stop()
        }
    }

    func shutdown() { stop() }

    private func start() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<CommandTabService>.fromOpaque(info).takeUnretainedValue()
            let keep = FeatureMeter.shared.time(.windowSwitcher) { MainActor.assumeIsolated { service.handle(type: type, event: event) } }
            return keep ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            isActive = false
            return
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        isActive = true
    }

    private func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
        isActive = false
        if WindowSwitcher.shared.isHeld { WindowSwitcher.shared.close() }
    }

    private static let tabKey: Int64 = 48, graveKey: Int64 = 50, escapeKey: Int64 = 53
    /// Key-ups to swallow, so an app never sees the up of a key whose down it never got.
    @ObservationIgnored private var swallowedUps: Set<Int64> = []

    /// Returns false to swallow the event.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        let switcher = WindowSwitcher.shared
        let flags = event.flags
        let command = flags.contains(.maskCommand)

        if type == .flagsChanged {
            // ⌘ let go while the switcher is up: go to the highlighted window.
            if switcher.isHeld, !command { switcher.commit() }
            return true
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            return swallowedUps.remove(key) == nil
        }
        guard type == .keyDown else { return true }
        let plainCommand = command && !flags.contains(.maskControl) && !flags.contains(.maskAlternate)
        let shift = flags.contains(.maskShift)

        if switcher.isHeld {
            guard command else { switcher.close(); return true }
            switch key {
            case Self.tabKey, Self.graveKey: switcher.step(shift ? -1 : 1)
            case 124, 125: switcher.step(1)        // right, down
            case 123, 126: switcher.step(-1)       // left, up
            case 13: switcher.closeHighlighted()   // W
            case 46: switcher.minimizeHighlighted() // M
            case 12: switcher.quitHighlighted()    // Q
            case Self.escapeKey: switcher.close()
            case 36, 76: switcher.commit()         // Return, Enter
            default: break
            }
            // Every key belongs to the switcher while it is up; nothing leaks to the app underneath.
            swallowedUps.insert(key)
            return false
        }

        guard plainCommand, key == Self.tabKey || key == Self.graveKey else { return true }
        let only = key == Self.graveKey ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        // Nothing to switch between: the key goes on to macOS as usual.
        guard switcher.showHeld(only: only, backwards: shift) else { return true }
        swallowedUps.insert(key)
        return false
    }
}
