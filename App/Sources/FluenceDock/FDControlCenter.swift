import AppKit
import AudioToolbox
import CoreAudio
import Observation
import SwiftUI

// MARK: - System helpers

enum FDSystem {
    /// Windows per process, counted from the window list (needs no permission; titles are not read).
    static func windowCounts(onScreenOnly: Bool = false) -> [pid_t: Int] {
        guard let list = CGWindowListCopyWindowInfo([onScreenOnly ? .optionOnScreenOnly : .optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var counts: [pid_t: Int] = [:]
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let width = b["Width"] as? Double, let height = b["Height"] as? Double, width > 60, height > 60 else { continue }
            counts[pid, default: 0] += 1
        }
        return counts
    }

    private static func defaultDevice(input: Bool) -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func deviceName(input: Bool) -> String {
        let dev = defaultDevice(input: input)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let n = name else { return input ? "No Microphone" : "No Output" }
        return n.takeRetainedValue() as String
    }

    private static func volumeAddress(_ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    static func outputVolume() -> Float {
        let dev = defaultDevice(input: false)
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = volumeAddress()
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else { return 0 }
        return v
    }

    static func setOutputVolume(_ value: Float) {
        let dev = defaultDevice(input: false)
        var v = max(0, min(1, value))
        var addr = volumeAddress()
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func isMuted() -> Bool {
        let dev = defaultDevice(input: false)
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &m) == noErr else { return false }
        return m != 0
    }

    static func setMuted(_ on: Bool) {
        let dev = defaultDevice(input: false)
        var m = UInt32(on ? 1 : 0)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }

    static func lockScreen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }

    /// Restart or shut down through the login window, which needs no Automation permission.
    @MainActor static func power(restart: Bool) {
        let alert = NSAlert()
        alert.messageText = restart ? "Restart this Mac?" : "Shut down this Mac?"
        alert.informativeText = "Apps will be asked to quit, and unsaved work may be lost."
        alert.alertStyle = .warning
        alert.addButton(withTitle: restart ? "Restart" : "Shut Down")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let code = restart ? "aevtrrst" : "aevtrsdn"
        NSAppleScript(source: "tell application \"loginwindow\" to «event \(code)»")?.executeAndReturnError(nil)
    }
}

// MARK: - Panel

final class FDCCPanel: NSPanel {
    var onClose: (() -> Void)?
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }
    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); onClose?() }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

@MainActor
@Observable
final class FDCCModel {
    var query = ""
    var counts: [pid_t: Int] = [:]
    var volume: Float = 0
    var muted = false
    var output = ""
    var input = ""
    var installed: [(name: String, url: URL)] = []
    var running: [NSRunningApplication] = []
    var pinned: [FDItem] = []
}

@MainActor
final class FDControlCenter {
    private var panel: FDCCPanel?
    let model = FDCCModel()
    var isOpen: Bool { panel?.isVisible ?? false }

    func toggle(anchoredTo anchor: NSRect) {
        if isOpen { close() } else { show(anchoredTo: anchor) }
    }

    func show(anchoredTo anchor: NSRect) {
        let store = FDStore.shared
        let s = store.s
        let m = model
        m.query = ""
        m.counts = FDSystem.windowCounts()
        m.volume = FDSystem.outputVolume()
        m.muted = FDSystem.isMuted()
        m.output = FDSystem.deviceName(input: false)
        m.input = FDSystem.deviceName(input: true)
        m.running = FDApps.shared.running
        var pins = s.ccPinnedItems.isEmpty ? store.active.items.filter { $0.kind == .app || $0.kind == .folder } : s.ccPinnedItems
        if s.ccSort == .aToZ { pins.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending } }
        m.pinned = pins
        m.installed = Self.scanApps()

        let p = FDCCPanel()
        p.onClose = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: FDCCView(model: m, close: { [weak self] in self?.close() }))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        let size = host.fittingSize
        var frame = NSRect(origin: .zero, size: size)
        let screen = FDScreens.dockFrame
        switch s.edge {
        // The panel carries 20pt of padding for its shadow, so its glass sits 6pt above the dock and level with its end.
        case .bottom: frame.origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + 6 - 20)
        case .left: frame.origin = NSPoint(x: anchor.maxX + 6 - 20, y: anchor.minY - 20)
        case .right: frame.origin = NSPoint(x: anchor.minX - size.width - 6 + 20, y: anchor.minY - 20)
        }
        frame.origin.x = max(screen.minX - 12, min(frame.origin.x, screen.maxX - size.width + 12))
        frame.origin.y = max(screen.minY + 8, min(frame.origin.y, screen.maxY - size.height - 30))
        p.setFrame(frame, display: true)
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        p.onClose = nil
        p.orderOut(nil)
        p.contentView = nil
    }

    private static func scanApps() -> [(name: String, url: URL)] {
        var out: [(String, URL)] = []
        for dir in ["/Applications", "/System/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for u in urls where u.pathExtension == "app" { out.append((u.deletingPathExtension().lastPathComponent, u)) }
        }
        return out.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }
}

// MARK: - View

struct FDCCView: View {
    let model: FDCCModel
    let close: () -> Void
    private let store = FDStore.shared
    @FocusState private var searching: Bool

    private var s: FDSettings { store.s }
    private var q: String { model.query.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            left.frame(width: CGFloat(s.ccPanelLeft))
            if s.ccRunning && q.isEmpty { right.frame(width: CGFloat(s.ccPanelRight)) }
        }
        .frame(minHeight: 436, alignment: .top)
        .padding(10)
        .fdPanel(22)
        .preferredColorScheme(s.panelScheme)
        .onAppear { searching = true }
    }

    // MARK: Left column

    private var left: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Type to search", text: Binding(get: { model.query }, set: { model.query = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
                    .onSubmit { if let first = results.first { open(first.url) } }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.1)))

            if !q.isEmpty {
                searchResults
            } else {
                if s.ccPinned { pinned }
                if s.ccProfiles { profiles }
                if s.ccSystem { system }
                if s.ccPower { power }
                if s.ccQuick { quick }
            }
        }
    }

    private var results: [(name: String, url: URL)] {
        model.installed.filter { $0.name.lowercased().contains(q) }.prefix(12).map { $0 }
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 2) {
            if results.isEmpty { Text("No apps match.").foregroundStyle(.secondary).padding(8) }
            ForEach(Array(results.enumerated()), id: \.offset) { i, r in
                Button { open(r.url) } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: r.url.path)).resizable().frame(width: 26, height: 26)
                        Text(r.name).font(.system(size: 13))
                        Spacer()
                        if i == 0 { Text("↩").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 9).fill(i == 0 ? Color.white.opacity(0.12) : .clear))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func caption(_ t: String) -> some View {
        Text(t).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
    }

    private var pinned: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption("PINNED")
            let cols = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
            if model.pinned.isEmpty {
                Text("Pin apps to the dock and they appear here.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            LazyVGrid(columns: cols, spacing: 8) {
                ForEach(model.pinned) { item in
                    Button {
                        if let p = item.path { open(URL(fileURLWithPath: p)) }
                    } label: {
                        VStack(spacing: 3) {
                            Image(nsImage: item.path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage()).resizable().frame(width: 28, height: 28)
                            Text(item.displayName).font(.system(size: 9)).lineLimit(1).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption("DOCK PROFILES")
            ForEach(store.profiles.filter(\.enabled)) { p in
                Button { store.activeProfileID = p.id } label: {
                    HStack(spacing: 10) {
                        Image(systemName: p.symbol).frame(width: 20)
                        Text(p.name).font(.system(size: 13, weight: .medium))
                        Spacer()
                        Image(systemName: p.id == store.activeProfileID ? "checkmark" : "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8).cardBackground()
                }.buttonStyle(.plain)
            }
        }
    }

    private var system: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption("SYSTEM")
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button { FDSystem.setMuted(!model.muted); model.muted = FDSystem.isMuted() } label: {
                        Image(systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 20)
                    }.buttonStyle(.plain)
                    Slider(value: Binding(get: { Double(model.volume) }, set: { model.volume = Float($0); FDSystem.setOutputVolume(Float($0)) }), in: 0...1)
                }
                Text(model.output).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
                HStack(spacing: 10) {
                    Image(systemName: "mic.fill").frame(width: 20)
                    Text(model.input).font(.system(size: 13)).lineLimit(1)
                    Spacer()
                }
            }
            .padding(10).cardBackground()
        }
    }

    private static let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    private var power: some View {
        LazyVGrid(columns: Self.cols, spacing: 6) {
            powerButton("lock.fill", "Lock Screen") { close(); FDSystem.lockScreen() }
            powerButton("arrow.clockwise", "Restart") { close(); FDSystem.power(restart: true) }
            powerButton("power", "Shut Down") { close(); FDSystem.power(restart: false) }
        }
    }

    private var quick: some View {
        let all = s.ccActions.filter { $0.showInCC && $0.kind != .empty }
        let shown = all.count > 6 ? Array(all.prefix(5)) : all
        return LazyVGrid(columns: Self.cols, spacing: 6) {
            ForEach(shown) { a in
                powerButton(a.icon, a.label, scale: a.scale) { close(); FDQuick.run(a) }
            }
            if all.count > shown.count {
                powerButton("ellipsis", "\(all.count - shown.count) more") { close(); FDController.shared.features.settingsWindow.show(page: .controlCenter) }
            }
        }
    }

    /// Every Control Center button is the same size, so the rows always line up.
    private func powerButton(_ symbol: String, _ help: String, scale: Double = 1, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14 * scale, weight: .medium))
                .frame(maxWidth: .infinity).frame(height: FDMetrics.controlButton)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
                .contentShape(Rectangle())
        }.buttonStyle(FDGlassButtonStyle()).help(help)
    }

    // MARK: Right column

    @State private var runPage = 0
    private var right: some View {
        let apps = model.running.sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        let per = 13
        let pages = max(1, (apps.count + per - 1) / per)
        let page = min(runPage, pages - 1)
        let slice = Array(apps.dropFirst(page * per).prefix(per))
        let first = slice.first?.processIdentifier ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            caption("RUNNING · \(apps.count)")
            VStack(spacing: 1) {
                ForEach(slice, id: \.processIdentifier) { app in
                    Button { app.unhide(); app.activate(options: [.activateAllWindows]); close() } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 18, height: 18)
                            Text(app.localizedName ?? "App").font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(model.counts[app.processIdentifier] ?? 0)").font(.system(size: 10, weight: .medium)).monospacedDigit()
                                .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.white.opacity(0.14)))
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 9).fill(app.processIdentifier == first ? Color.accentColor.opacity(0.55) : .clear))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
            if pages > 1 {
                HStack(spacing: 8) {
                    Spacer()
                    Button { runPage = max(0, page - 1) } label: { Image(systemName: "chevron.left").frame(width: 22, height: 18).cardBackground() }.buttonStyle(.plain).disabled(page == 0)
                    ForEach(0..<pages, id: \.self) { i in Circle().fill(Color.white.opacity(i == page ? 0.9 : 0.3)).frame(width: 5, height: 5) }
                    Button { runPage = min(pages - 1, page + 1) } label: { Image(systemName: "chevron.right").frame(width: 22, height: 18).cardBackground() }.buttonStyle(.plain).disabled(page == pages - 1)
                    Spacer()
                }.font(.system(size: 9))
            }
        }
    }

    private func open(_ url: URL) {
        close()
        NSWorkspace.shared.open(url)
    }
}

extension View {
    func cardBackground() -> some View {
        background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.09))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)))
    }
}

extension FDControlCenter {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}

@MainActor
enum FDQuick {
    static func run(_ a: FDQuickAction) {
        switch a.kind {
        case .openSettings: FDController.shared.features.settingsWindow.show()
        case .restartApp: FDControlCenter.relaunch()
        case .quitApp: NSApp.terminate(nil)
        case .fileTray: FDController.shared.features.tray.show()
        case .launchItem: if !a.target.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: a.target)) }
        case .runShortcut:
            guard !a.target.isEmpty else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", a.target]
            try? p.run()
        case .empty: break
        }
    }
}

struct FDCCEditors: View {
    private let store = FDStore.shared
    @State private var selected: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pinned Items").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
            FDCardRow(title: "Sort Order", desc: "How the pinned grid is ordered", trailing: AnyView(
                Picker("", selection: Binding(get: { store.s.ccSort }, set: { store.s.ccSort = $0 })) { ForEach(FDPinnedSort.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().pickerStyle(.menu).fixedSize()))
            VStack(alignment: .leading, spacing: 6) {
                if store.s.ccPinnedItems.isEmpty { Text("No pinned items. The panel falls back to your dock profile's apps.").font(.system(size: 12)).foregroundStyle(.secondary) }
                ForEach(store.s.ccPinnedItems) { item in
                    HStack(spacing: 8) {
                        Image(nsImage: item.path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage()).resizable().frame(width: 22, height: 22)
                        Text(item.displayName).font(.system(size: 13))
                        Spacer()
                        Button { store.s.ccPinnedItems.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Add App") { pick(app: true) }.buttonStyle(.bordered)
                    Button("Add Folder") { pick(app: false) }.buttonStyle(.bordered)
                }
            }.padding(12).background(FDCardBackground(opacity: 0.04))

            Text("Quick Actions").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
            FDNote(symbol: "info.circle", text: "Quick Actions fill a row at the foot of the Control Center; past eight, extra slots are left out.")
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 4) {
                    ForEach(store.s.ccActions) { a in
                        Button { selected = a.id } label: {
                            HStack(spacing: 8) { Image(systemName: a.icon).frame(width: 18); Text(a.label).font(.system(size: 13, weight: .medium)); Spacer() }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10).fill(current?.id == a.id ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.03)))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Button { let n = FDQuickAction(); store.s.ccActions.append(n); selected = n.id } label: {
                        Label("Add Slot", systemImage: "plus").font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 8)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary.opacity(0.6)))
                    }.buttonStyle(.plain)
                }.padding(8).frame(width: 220).background(FDCardBackground(opacity: 0.04))
                if let a = current { editor(a) }
            }
        }
    }

    private var current: FDQuickAction? { store.s.ccActions.first { $0.id == selected } ?? store.s.ccActions.first }

    private func edit(_ id: UUID, _ f: (inout FDQuickAction) -> Void) {
        guard let i = store.s.ccActions.firstIndex(where: { $0.id == id }) else { return }
        var a = store.s.ccActions[i]; f(&a); store.s.ccActions[i] = a
    }

    private func editor(_ a: FDQuickAction) -> some View {
        VStack(spacing: 6) {
            FDCardRow(title: "Action", desc: "", trailing: AnyView(Picker("", selection: Binding(get: { a.kind }, set: { v in edit(a.id) { $0.kind = v } })) {
                ForEach(FDQuickKind.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }.labelsHidden().pickerStyle(.menu).fixedSize()))
            if a.kind == .launchItem || a.kind == .runShortcut {
                FDCardRow(title: a.kind == .launchItem ? "Item" : "Shortcut Name", desc: a.kind == .launchItem ? "An app, file or folder to open" : "The name of a macOS Shortcut", trailing: AnyView(HStack {
                    TextField("", text: Binding(get: { a.target }, set: { v in edit(a.id) { $0.target = v } })).textFieldStyle(.roundedBorder).frame(width: 180)
                    if a.kind == .launchItem { Button("Choose…") { let p = NSOpenPanel(); p.canChooseDirectories = true; if p.runModal() == .OK, let u = p.url { edit(a.id) { $0.target = u.path } } }.buttonStyle(.bordered) }
                }))
            }
            FDCardRow(title: "Show in Control Center", desc: "Turn off for actions you only want on the dock's Quick Actions widget", trailing: AnyView(
                Toggle("", isOn: Binding(get: { a.showInCC }, set: { v in edit(a.id) { $0.showInCC = v } })).labelsHidden().toggleStyle(.switch)))
            FDCardRow(title: "Name", desc: "", trailing: AnyView(TextField(a.kind.title, text: Binding(get: { a.name }, set: { v in edit(a.id) { $0.name = v } })).textFieldStyle(.roundedBorder).frame(width: 200)))
            FDCardRow(title: "SF Symbol", desc: "", trailing: AnyView(HStack {
                Image(systemName: a.icon)
                TextField(a.kind.symbol, text: Binding(get: { a.symbol }, set: { v in edit(a.id) { $0.symbol = v } })).textFieldStyle(.roundedBorder).frame(width: 180)
            }))
            FDCardRow(title: "Icon Size", desc: "Scale the icon relative to its default size", trailing: AnyView(HStack {
                Slider(value: Binding(get: { a.scale }, set: { v in edit(a.id) { $0.scale = v } }), in: 0.6...1.8, step: 0.1).frame(width: 160)
                Text(String(format: "%.1f×", a.scale)).monospacedDigit()
            }))
            FDCardRow(title: "Reset", desc: "Clear this slot", trailing: AnyView(HStack {
                Button("Reset") { edit(a.id) { $0 = FDQuickAction(id: $0.id) } }.buttonStyle(.bordered)
                Button("Delete", role: .destructive) { store.s.ccActions.removeAll { $0.id == a.id }; selected = nil }.buttonStyle(.bordered)
            }))
        }
    }

    private func pick(app: Bool) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        if app { p.allowedContentTypes = [.application]; p.directoryURL = URL(fileURLWithPath: "/Applications") } else { p.canChooseDirectories = true; p.canChooseFiles = false }
        guard p.runModal() == .OK else { return }
        for u in p.urls { store.s.ccPinnedItems.append(app ? .app(at: u) : FDItem(kind: .folder, path: u.path)) }
    }
}
