import Darwin
import Foundation
import Observation

/// The background features that do work on their own, so what each one costs can be shown.
enum MeteredFeature: String, CaseIterable, Identifiable, Sendable {
    case smoothScroll, typingAssist, textActions, radial, finderCut, windowSwipe, greenButton, hyperKey
    case quitOnLastWindow, dockBar, focusLedger, lofi, fluenceDock

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smoothScroll: "Smooth scrolling"
        case .typingAssist: "Typing help (snippets, emoji, typos, GIFs)"
        case .textActions: "Text selection bar"
        case .radial: "Radial menu"
        case .finderCut: "Finder cut and paste"
        case .windowSwipe: "Swipe on title bars"
        case .greenButton: "Green button maximizes"
        case .hyperKey: "Hyper key"
        case .quitOnLastWindow: "Quit on last window"
        case .dockBar: "Dock bar and its widgets"
        case .focusLedger: "Focus Ledger"
        case .lofi: "Lofi player"
        case .fluenceDock: "Fluence Dock"
        }
    }

    var symbol: String {
        switch self {
        case .smoothScroll: "scroll"
        case .typingAssist: "keyboard"
        case .textActions: "wand.and.stars"
        case .radial: "circle.hexagongrid"
        case .finderCut: "scissors"
        case .windowSwipe: "hand.draw"
        case .greenButton: "arrow.up.left.and.arrow.down.right"
        case .hyperKey: "capslock"
        case .quitOnLastWindow: "xmark.square"
        case .dockBar: "dock.rectangle"
        case .focusLedger: "hourglass"
        case .lofi: "headphones"
        case .fluenceDock: "dock.arrow.up.rectangle"
        }
    }

    /// The Settings page where it is switched on or off.
    var settingsPane: String {
        switch self {
        case .smoothScroll: "smooth-scroll"
        case .typingAssist: "tool-snippets"
        case .textActions: "tool-text-actions"
        case .radial: "radial"
        case .finderCut: "finder-cut"
        case .windowSwipe: "tool-windows"
        case .greenButton: "tool-windows"
        case .hyperKey: "shortcuts"
        case .quitOnLastWindow: "quit-on-close"
        case .dockBar, .focusLedger, .lofi: "dock-bar"
        case .fluenceDock: "fluence-dock"
        }
    }
}

/// Adds up the time each feature spends running its own code. Called from event-tap callbacks and timers, so it is
/// thread-safe and cheap: one clock read either side and a lock.
final class FeatureMeter: @unchecked Sendable {
    static let shared = FeatureMeter()

    private let lock = NSLock()
    private var nanos: [MeteredFeature: UInt64] = [:]
    private var calls: [MeteredFeature: Int] = [:]
    private var tapDisables: [MeteredFeature: Int] = [:]

    /// macOS switched an event tap off (the app was too slow to answer, or input was disabled) and it was turned back on.
    func noteTapDisabled(_ feature: MeteredFeature) {
        lock.lock(); tapDisables[feature, default: 0] += 1; lock.unlock()
    }

    func tapDisableCount(_ feature: MeteredFeature) -> Int {
        lock.lock(); defer { lock.unlock() }
        return tapDisables[feature] ?? 0
    }

    @discardableResult
    func time<T>(_ feature: MeteredFeature, _ body: () -> T) -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = body()
        let spent = DispatchTime.now().uptimeNanoseconds &- start
        lock.lock()
        nanos[feature, default: 0] &+= spent
        calls[feature, default: 0] += 1
        lock.unlock()
        return result
    }

    /// Takes what has been added up since the last call.
    func drain() -> [MeteredFeature: (nanos: UInt64, calls: Int)] {
        lock.lock(); defer { lock.unlock() }
        var out: [MeteredFeature: (UInt64, Int)] = [:]
        for feature in MeteredFeature.allCases { out[feature] = (nanos[feature] ?? 0, calls[feature] ?? 0) }
        nanos = [:]
        calls = [:]
        return out.mapValues { (nanos: $0.0, calls: $0.1) }
    }
}

/// What the Performance page shows: each feature's share of one CPU core over the last half minute, whether it is
/// on, and what the whole app and its helper are using.
@MainActor
@Observable
final class FeatureCosts {
    static let shared = FeatureCosts()

    struct Row: Identifiable {
        let feature: MeteredFeature
        var isOn: Bool
        /// Percent of one core, averaged over the recent window.
        var cpu: Double
        var events: Int
        /// Times macOS switched this feature's event tap off since launch.
        var tapDisables = 0
        var memory: UInt64? = nil
        var id: String { feature.rawValue }
    }

    private(set) var rows: [Row] = []
    /// Everything the app does, as a percent of one core, and the part the features above account for.
    private(set) var appCPU: Double = 0
    private(set) var featuresCPU: Double = 0
    private(set) var dockCPU: Double = 0
    private(set) var dockMemory: UInt64 = 0

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var window: [[MeteredFeature: UInt64]] = []
    @ObservationIgnored private var eventWindow: [[MeteredFeature: Int]] = []
    @ObservationIgnored private var appWindow: [Double] = []
    @ObservationIgnored private var lastApp: UInt64 = 0
    @ObservationIgnored private var lastWall = Date()
    private static let interval: TimeInterval = 2
    private static let windowSize = 15   // 30 seconds

    func start() {
        guard task == nil else { return }
        _ = FeatureMeter.shared.drain()
        lastApp = Self.appTime()
        lastWall = Date()
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.interval))
                self?.sample()
            }
        }
        sample()
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Process CPU time (user + system) in nanoseconds.
    private static func appTime() -> UInt64 {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return 0 }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let ticks = usage.ri_user_time &+ usage.ri_system_time
        return ticks &* UInt64(base.numer) / UInt64(max(base.denom, 1))
    }

    private func sample() {
        let now = Date()
        let wall = max(now.timeIntervalSince(lastWall), 0.1)
        lastWall = now
        let drained = FeatureMeter.shared.drain()
        window.append(drained.mapValues { $0.nanos })
        eventWindow.append(drained.mapValues { $0.calls })
        let app = Self.appTime()
        appWindow.append(Double(app &- lastApp) / (wall * 1e9) * 100)
        lastApp = app
        if window.count > Self.windowSize { window.removeFirst(); eventWindow.removeFirst(); appWindow.removeFirst() }

        let seconds = Double(window.count) * Self.interval
        var built: [Row] = []
        for feature in MeteredFeature.allCases {
            let total = window.reduce(0.0) { $0 + Double($1[feature] ?? 0) }
            let events = eventWindow.reduce(0) { $0 + ($1[feature] ?? 0) }
            let on = Self.isOn(feature)
            let mem: UInt64? = (feature == .fluenceDock && on) ? FluenceDockController.shared.memoryFootprint : nil
            built.append(Row(feature: feature, isOn: on, cpu: total / (seconds * 1e9) * 100, events: events,
                             tapDisables: FeatureMeter.shared.tapDisableCount(feature), memory: mem))
        }
        rows = built.sorted { ($0.isOn ? 1 : 0, $0.cpu) > ($1.isOn ? 1 : 0, $1.cpu) }
        appCPU = appWindow.isEmpty ? 0 : appWindow.reduce(0, +) / Double(appWindow.count)
        featuresCPU = built.reduce(0) { $0 + $1.cpu }
        dockCPU = built.first { $0.feature == .fluenceDock }?.cpu ?? 0
        dockMemory = FluenceDockController.shared.memoryFootprint
    }

    private static func isOn(_ feature: MeteredFeature) -> Bool {
        switch feature {
        case .smoothScroll: SmoothScroll.shared.enabled
        case .typingAssist: TypingAssist.shared.isRunning
        case .textActions: TextActionsSettings.barEnabled
        case .radial: RadialModel.shared.isEnabled
        case .finderCut: FinderCutPaste.shared.isEnabled
        case .windowSwipe: TitleBarSwipe.shared.isEnabled
        case .greenButton: GreenButtonMaximize.shared.isEnabled
        case .hyperKey: HyperKeyService.shared.isEnabled
        case .quitOnLastWindow: QuitOnLastWindow.shared.isEnabled
        case .dockBar: true
        case .focusLedger: DockBarController.shared.isWidgetEnabled("focus-ledger")
        case .lofi: LofiPlayer.shared.isPlaying
        case .fluenceDock: FluenceDockController.shared.isEnabled
        }
    }
}
