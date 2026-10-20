import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// One connected display, with the controls that work for it.
struct DisplayInfo: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltIn: Bool
    let size: CGSize
}

struct DisplayMode: Identifiable, Hashable {
    let id: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let refresh: Double
    var isHiDPI: Bool { pixelWidth > width }
    var title: String {
        "\(width) × \(height)" + (refresh > 0 ? " · \(Int(refresh.rounded())) Hz" : "") + (isHiDPI ? " · HiDPI" : "")
    }
}

/// Brightness and resolution for each display. Built-in displays use the system's own brightness; others are
/// dimmed in software (their colour tables), which works on any monitor and is undone on quit.
@MainActor
@Observable
final class DisplayControls {
    static let shared = DisplayControls()
    private static let levelsKey = "displaySoftwareLevels"

    private(set) var displays: [DisplayInfo] = []
    private(set) var levels: [CGDirectDisplayID: Double] = [:]
    /// A resolution change waiting to be confirmed, with the mode to go back to.
    private(set) var pendingRevert: (display: CGDirectDisplayID, mode: CGDisplayMode, seconds: Int)?
    @ObservationIgnored private var revertTimer: Timer?
    @ObservationIgnored private var observer: NSObjectProtocol?

    // The system's private brightness calls for built-in displays.
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let services = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    init() {
        refresh()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayControls.shared.refresh(); DisplayControls.shared.reapplySoftware() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            CGDisplayRestoreColorSyncSettings()
        }
    }

    func refresh() {
        displays = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            return DisplayInfo(id: id, name: screen.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0, size: screen.frame.size)
        }
        var next: [CGDirectDisplayID: Double] = [:]
        let saved = UserDefaults.standard.dictionary(forKey: Self.levelsKey) as? [String: Double] ?? [:]
        for display in displays { next[display.id] = display.isBuiltIn ? systemBrightness(display.id) : (saved[Self.key(display.id)] ?? 1) }
        levels = next
    }

    private static func key(_ id: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(), let text = CFUUIDCreateString(nil, uuid) as String? { return text }
        return String(id)
    }

    private func systemBrightness(_ id: CGDirectDisplayID) -> Double {
        guard let services, let symbol = dlsym(services, "DisplayServicesGetBrightness") else { return 1 }
        var value: Float = 1
        _ = unsafeBitCast(symbol, to: GetBrightness.self)(id, &value)
        return Double(value)
    }

    func setBrightness(_ value: Double, for display: DisplayInfo) {
        let clamped = min(max(value, 0.05), 1)
        levels[display.id] = clamped
        if display.isBuiltIn {
            if let services, let symbol = dlsym(services, "DisplayServicesSetBrightness") {
                _ = unsafeBitCast(symbol, to: SetBrightness.self)(display.id, Float(clamped))
            }
        } else {
            applySoftware(clamped, to: display.id)
            var saved = UserDefaults.standard.dictionary(forKey: Self.levelsKey) as? [String: Double] ?? [:]
            saved[Self.key(display.id)] = clamped
            UserDefaults.standard.set(saved, forKey: Self.levelsKey)
        }
    }

    private func applySoftware(_ level: Double, to id: CGDirectDisplayID) {
        let f = Float(level)
        CGSetDisplayTransferByFormula(id, 0, f, 1, 0, f, 1, 0, f, 1)
    }

    /// After a display comes back, its dimming comes back too.
    func reapplySoftware() {
        for display in displays where !display.isBuiltIn {
            if let level = levels[display.id], level < 0.999 { applySoftware(level, to: display.id) }
        }
    }

    func resetBrightness(for display: DisplayInfo) {
        if display.isBuiltIn { return }
        setBrightness(1, for: display)
    }

    // MARK: Resolution

    func modes(for display: DisplayInfo) -> [DisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let all = CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode] else { return [] }
        var seen = Set<String>()
        return all.filter { $0.isUsableForDesktopGUI() }.compactMap { mode in
            let item = DisplayMode(id: mode.ioDisplayModeID, width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth, refresh: mode.refreshRate)
            return seen.insert(item.title).inserted ? item : nil
        }.sorted { ($0.width * $0.height, $0.refresh) > ($1.width * $1.height, $1.refresh) }
    }

    func currentModeID(for display: DisplayInfo) -> Int32? { CGDisplayCopyDisplayMode(display.id)?.ioDisplayModeID }

    func setMode(_ target: DisplayMode, for display: DisplayInfo) {
        guard let previous = CGDisplayCopyDisplayMode(display.id) else { return }
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let all = CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode],
              let mode = all.first(where: { $0.ioDisplayModeID == target.id }) else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayWithDisplayMode(config, display.id, mode, nil)
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else { CGCancelDisplayConfiguration(config); return }
        // A resolution the monitor can't show would leave a black screen; go back unless it is kept.
        pendingRevert = (display.id, previous, 10)
        revertTimer?.invalidate()
        revertTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            FeatureMeter.shared.time(.displayControls) { MainActor.assumeIsolated { DisplayControls.shared.tickRevert() } }
        }
    }

    private func tickRevert() {
        guard var pending = pendingRevert else { revertTimer?.invalidate(); return }
        pending.seconds -= 1
        if pending.seconds <= 0 { revert() } else { pendingRevert = pending }
    }

    func keepMode() {
        revertTimer?.invalidate()
        pendingRevert = nil
    }

    func revert() {
        revertTimer?.invalidate()
        guard let pending = pendingRevert else { return }
        pendingRevert = nil
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayWithDisplayMode(config, pending.display, pending.mode, nil)
        CGCompleteDisplayConfiguration(config, .forSession)
    }
}

struct DisplayControlsSection: View {
    @State private var controls = DisplayControls.shared

    var body: some View {
        Section {
            ForEach(controls.displays) { display in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display").frame(width: 22).foregroundStyle(.secondary)
                        Text(display.name)
                        Spacer()
                        Text("\(Int(display.size.width)) × \(Int(display.size.height))").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "sun.min").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { controls.levels[display.id] ?? 1 },
                                              set: { controls.setBrightness($0, for: display) }), in: 0.05...1)
                            .accessibilityLabel("Brightness of \(display.name)")
                        Image(systemName: "sun.max").foregroundStyle(.secondary)
                        if !display.isBuiltIn {
                            Button("Reset") { controls.resetBrightness(for: display) }.controlSize(.small)
                        }
                    }
                    let modes = controls.modes(for: display)
                    if modes.count > 1 {
                        Picker("Resolution", selection: Binding(get: { controls.currentModeID(for: display) ?? 0 },
                                                                set: { id in if let mode = modes.first(where: { $0.id == id }) { controls.setMode(mode, for: display) } })) {
                            ForEach(modes.prefix(16)) { Text($0.title).tag($0.id) }
                        }
                        .pickerStyle(.menu)
                    }
                    if !display.isBuiltIn {
                        Text("This display is dimmed in software, so it also dims what is on it. Its own brightness buttons are unaffected.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if let pending = controls.pendingRevert {
                HStack {
                    Label("Keep this resolution? Going back in \(pending.seconds) s.", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Keep") { controls.keepMode() }.buttonStyle(.borderedProminent)
                    Button("Go Back") { controls.revert() }
                }
                .accessibilityIdentifier("display-revert")
            }
        } header: { Text("Displays") } footer: {
            Text("Built-in displays use macOS's own brightness. Other monitors are dimmed in software, which works on any monitor. Changing resolution asks you to confirm and goes back by itself if you don't.")
        }
        .onAppear { controls.refresh() }
    }
}

extension LauncherTool {
    @MainActor static let displays = LauncherTool(
        id: "displays", title: "Displays & Layouts", summary: "Brightness and resolution per display, saved window layouts and light and dark by time",
        symbol: "display.2", tint: .gray,
        keywords: ["display", "displays", "monitor", "brightness", "resolution", "layout", "layouts", "dim", "dark mode schedule", "external monitor"],
        screen: { _ in AnyView(DisplaysScreen()) },
        options: { AnyView(DisplaysOptions()) }
    )
}

/// The same controls the Settings page has, inside the launcher.
struct DisplaysScreen: View {
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                Text("Displays & Layouts").font(.title3.weight(.semibold))
                Spacer()
            }
            Form {
                DisplayControlsSection()
                DisplayLayoutsSection()
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .toolbar(.hidden)
    }
}

struct DisplaysOptions: View {
    var body: some View {
        DisplayControlsSection()
        DisplayLayoutsSection()
        AppearanceScheduleSection()
    }
}
