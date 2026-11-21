import AppKit
import AudioToolbox
import CoreAudio
import Observation
import SwiftUI

/// What sliding along a trackpad edge changes.
enum EdgeAction: String, CaseIterable, Identifiable {
    case none, volume, brightness
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Nothing"
        case .volume: "Volume"
        case .brightness: "Brightness"
        }
    }
    var symbol: String {
        switch self {
        case .none: "minus"
        case .volume: "speaker.wave.2.fill"
        case .brightness: "sun.max.fill"
        }
    }
}

/// The Mac's output volume and the main display's brightness, each as 0…1.
enum SystemLevels {
    private static var outputDevice: AudioObjectID? {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    private static func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    static var volume: Double? {
        get {
            guard let device = outputDevice else { return nil }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            var address = volumeAddress()
            guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
            return Double(value)
        }
        set {
            guard let device = outputDevice, let newValue else { return }
            var value = Float32(min(max(newValue, 0), 1))
            var address = volumeAddress()
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    nonisolated(unsafe) private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    /// The built-in (or main) display's brightness. nil when the display can't be dimmed from software.
    static var brightness: Double? {
        get {
            guard let displayServices, let symbol = dlsym(displayServices, "DisplayServicesGetBrightness") else { return nil }
            typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
            var value: Float = 0
            guard unsafeBitCast(symbol, to: Get.self)(CGMainDisplayID(), &value) == 0 else { return nil }
            return Double(value)
        }
        set {
            guard let displayServices, let symbol = dlsym(displayServices, "DisplayServicesSetBrightness"), let newValue else { return }
            typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
            _ = unsafeBitCast(symbol, to: Set.self)(CGMainDisplayID(), Float(min(max(newValue, 0), 1)))
        }
    }

    static func level(for action: EdgeAction) -> Double? {
        switch action {
        case .none: nil
        case .volume: volume
        case .brightness: brightness
        }
    }

    private static let writer = DispatchQueue(label: "fluence.levels", qos: .userInteractive)
    private static let pending = NSLock()
    nonisolated(unsafe) private static var latest: [EdgeAction: Double] = [:]

    /// Writes happen off the main thread and only the newest value is kept, so a fast slide never queues up.
    static func set(_ value: Double, for action: EdgeAction) {
        guard action != .none else { return }
        pending.lock()
        let idle = latest.isEmpty
        latest[action] = value
        pending.unlock()
        guard idle else { return }
        writer.async {
            while true {
                pending.lock()
                guard let (key, next) = latest.first else { pending.unlock(); return }
                latest[key] = nil
                pending.unlock()
                if key == .volume { volume = next } else { brightness = next }
            }
        }
    }
}

/// Follows one finger on the trackpad and decides whether it is sliding along an edge. Pure logic, so it can be
/// tested with made-up touches.
struct EdgeSlideTracker {
    /// The tracker works on one axis pair: "across" is the distance from the edge, "along" is travel along it.
    /// For the top and bottom edges, across is the height and along is the width.
    enum Edge { case bottom, top }
    enum Event: Equatable {
        case began(Edge)
        /// How far the finger has travelled along the edge since the slide began, as a fraction of the trackpad's width.
        case moved(Double)
        case ended
    }

    /// How much of the trackpad's height counts as the edge.
    var band: Float = 0.10

    private enum State { case idle, candidate(Edge, x: Float, y: Float), sliding(Edge, y: Float), ignored }
    private var state = State.idle

    var isSliding: Bool { if case .sliding = state { true } else { false } }

    mutating func frame(fingers: Int, x: Float, y: Float) -> Event? {
        switch state {
        case .idle:
            // A touch that lands anywhere but the edge is ordinary pointing; so is anything with two fingers.
            guard fingers == 1 else { if fingers > 1 { state = .ignored }; return nil }
            if x <= band { state = .candidate(.bottom, x: x, y: y) }
            else if x >= 1 - band { state = .candidate(.top, x: x, y: y) }
            else { state = .ignored }
            return nil
        case .candidate(let edge, let startX, let startY):
            guard fingers == 1 else { state = fingers == 0 ? .idle : .ignored; return nil }
            let dx = abs(x - startX), dy = abs(y - startY)
            // Heading into the trackpad: a pointer movement that happened to start at the edge.
            if dx > 0.035, dx > dy * 0.6 { state = .ignored; return nil }
            if (edge == .bottom && x > band * 1.8) || (edge == .top && x < 1 - band * 1.8) { state = .ignored; return nil }
            // Clearly travelling along the edge.
            if dy > 0.035, dx < dy * 0.5 {
                state = .sliding(edge, y: y)
                return .began(edge)
            }
            return nil
        case .sliding(_, let startY):
            // A second finger, or lifting off, ends it. Wandering inward does not: the hand drifts while sliding.
            guard fingers == 1 else { state = fingers == 0 ? .idle : .ignored; return .ended }
            return .moved(Double(y - startY))
        case .ignored:
            if fingers == 0 { state = .idle }
            return nil
        }
    }

    mutating func reset() { state = .idle }
}

/// Slide one finger along the top or bottom edge of the trackpad to change the volume or the brightness.
@MainActor
@Observable
final class EdgeSliderService {
    static let shared = EdgeSliderService()
    static let enabledKey = "edgeSlidersEnabled"
    static let topKey = "edgeSliderTop", bottomKey = "edgeSliderBottom"
    static let bandKey = "edgeSliderBand", sensitivityKey = "edgeSliderSensitivity"
    static let hapticsKey = "edgeSliderHaptics"

    private(set) var isRunning = false
    /// False when the trackpad's touches can't be read on this Mac.
    private(set) var isAvailable = true
    @ObservationIgnored private let feed = EdgeFeed()
    /// True once the trackpad's readings have been seen to make sense; slides do nothing before then.
    var isReady: Bool { feed.trusted }
    @ObservationIgnored private var action = EdgeAction.none
    @ObservationIgnored private var startLevel = 0.0
    @ObservationIgnored private var pointerHeld = false
    @ObservationIgnored private var hud: LevelHUD?
    @ObservationIgnored private var lastDetent = 0
    @ObservationIgnored private var atEnd = false

    /// True while a slide is changing a level; other watchers of the volume stay quiet meanwhile.
    var isAdjusting: Bool { action != .none }
    var hapticsEnabled: Bool { UserDefaults.standard.object(forKey: Self.hapticsKey) as? Bool ?? true }
    /// A tap on the trackpad for each 1/32 step of the level, and a firmer one on reaching the minimum or maximum.
    private func tick(_ level: Double) {
        guard hapticsEnabled else { return }
        let detent = Int((level * 32).rounded())
        let end = level <= 0 || level >= 1
        defer { lastDetent = detent; atEnd = end }
        if end, !atEnd {
            TrackpadTouches.shared.tap(strong: true)
        } else if detent != lastDetent, !end {
            TrackpadTouches.shared.tap(strong: false)
        }
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    var topAction: EdgeAction { EdgeAction(rawValue: UserDefaults.standard.string(forKey: Self.topKey) ?? "") ?? .brightness }
    var bottomAction: EdgeAction { EdgeAction(rawValue: UserDefaults.standard.string(forKey: Self.bottomKey) ?? "") ?? .volume }
    var band: Double { min(max(UserDefaults.standard.object(forKey: Self.bandKey) as? Double ?? 0.10, 0.05), 0.20) }
    /// How much of the full range one slide the width of the trackpad covers.
    var sensitivity: Double { min(max(UserDefaults.standard.object(forKey: Self.sensitivityKey) as? Double ?? 1.3, 0.5), 3) }

    /// Makes the listener match the setting. Safe to call at any time.
    func apply() {
        let wanted = (isEnabled && (topAction != .none || bottomAction != .none)) || CommandLine.arguments.contains("--edge-trace")
        feed.setBand(Float(band))
        if wanted, !isRunning {
            feed.handler = { [weak self] event in
                DispatchQueue.main.async { FeatureMeter.shared.time(.edgeSliders) { MainActor.assumeIsolated { self?.handle(event) } } }
            }
            isAvailable = feed.start()
            isRunning = isAvailable
        } else if !wanted, isRunning {
            feed.stop()
            isRunning = false
            release()
        }
    }

    func shutdown() {
        if isRunning { feed.stop() }
        isRunning = false
        release()
    }

    func handle(_ event: EdgeSlideTracker.Event) {
        switch event {
        case .began(let edge):
            // Swipe Pad owns the pointer and the trackpad while it is on.
            guard !SwipePadService.shared.isActive else { action = .none; return }
            let wanted = edge == .top ? topAction : bottomAction
            guard wanted != .none, let level = SystemLevels.level(for: wanted) else { action = .none; return }
            action = wanted
            startLevel = level
            lastDetent = Int((level * 32).rounded())
            atEnd = level <= 0 || level >= 1
            // The pointer stays where it is while the finger slides, instead of running across the screen.
            CGAssociateMouseAndMouseCursorPosition(0)
            pointerHeld = true
            show(level)
        case .moved(let travel):
            guard action != .none else { return }
            let level = min(max(startLevel + travel * sensitivity, 0), 1)
            SystemLevels.set(level, for: action)
            tick(level)
            show(level)
        case .ended:
            release()
        }
    }

    private func release() {
        if pointerHeld { CGAssociateMouseAndMouseCursorPosition(1) }
        pointerHeld = false
        action = .none
        hud?.dismiss(after: 0.9)
    }

    private func show(_ level: Double) {
        if hud == nil { hud = LevelHUD() }
        hud?.show(symbol: action == .volume && level < 0.005 ? "speaker.slash.fill" : action.symbol, level: level)
    }
}

/// Reads the trackpad's touches on its own thread and reports slides. Kept off the main actor so pointing is
/// never held up by it.
final class EdgeFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = EdgeSlideTracker()
    var handler: (@Sendable (EdgeSlideTracker.Event) -> Void)?

    func setBand(_ band: Float) { lock.lock(); tracker.band = band; lock.unlock() }

    /// `--edge-trace`: the range of positions seen, logged every few seconds, to check the feed is read correctly.
    private let tracing = CommandLine.arguments.contains("--edge-trace")
    private var seen = 0, minX: Float = 9, maxX: Float = -9, minY: Float = 9, maxY: Float = -9, events = 0
    /// The touch positions come from a private part of macOS whose layout could change. Slides are only acted
    /// on once the readings have proved themselves: always inside the trackpad, and seen moving over a good part
    /// of it in both directions. Readings that are garbage never pass, so nothing can misfire.
    private var implausible = false
    private(set) var trusted = false

    func start() -> Bool {
        TrackpadTouches.shared.onFrame = { [weak self] fingers, x, y in
            guard let self else { return }
            if fingers == 1, !self.trusted || self.tracing {
                self.seen += 1
                if !x.isFinite || !y.isFinite || x < -0.05 || x > 1.05 || y < -0.05 || y > 1.05 { self.implausible = true }
                self.minX = min(self.minX, x); self.maxX = max(self.maxX, x); self.minY = min(self.minY, y); self.maxY = max(self.maxY, y)
                if !self.implausible, self.maxX - self.minX > 0.3, self.maxY - self.minY > 0.3 { self.trusted = true }
                if self.tracing, self.seen % 150 == 0 { NSLog("edge-trace: %d single-finger frames, x %.2f…%.2f, y %.2f…%.2f, slides begun %d", self.seen, self.minX, self.maxX, self.minY, self.maxY, self.events) }
            }
            self.lock.lock()
            // Top and bottom edges: the tracker's "across" is the height, and its "along" is the width, so a
            // slide to the right raises the level.
            let event = self.tracker.frame(fingers: fingers, x: y, y: x)
            self.lock.unlock()
            if case .began = event { self.events += 1 }
            if let event, self.trusted { self.handler?(event) }
        }
        return TrackpadTouches.shared.start()
    }

    func stop() {
        TrackpadTouches.shared.onFrame = nil
        TrackpadTouches.shared.stop()
        lock.lock(); tracker.reset(); lock.unlock()
    }
}

/// A small level bar near the bottom of the screen, in the manner of the system's own volume display.
@MainActor
private final class LevelHUD {
    @Observable final class Model { var symbol = "speaker.wave.2.fill"; var level = 0.0 }
    private let model = Model()
    private let panel: NSPanel
    private var hide: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 54), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.identifier = ScreenGrabber.chromeIdentifier
        let host = NSHostingView(rootView: LevelHUDView(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    func show(symbol: String, level: Double) {
        hide?.cancel()
        model.symbol = symbol
        model.level = level
        if !panel.isVisible || panel.alphaValue < 1 {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let screen {
                let area = screen.dockClearFrame
                panel.setFrameOrigin(NSPoint(x: screen.frame.midX - 130, y: area.minY + 28))
            }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func dismiss(after delay: TimeInterval) {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; self.panel.animator().alphaValue = 0 },
                                                     completionHandler: { MainActor.assumeIsolated { self.panel.orderOut(nil) } })
            }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

private struct LevelHUDView: View {
    let model: LevelHUD.Model
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.symbol).font(.system(size: 17, weight: .medium)).frame(width: 26)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white).frame(width: max(6, proxy.size.width * model.level))
                }
            }
            .frame(height: 6)
            Text("\(Int((model.level * 100).rounded()))").font(.system(size: 13, weight: .semibold).monospacedDigit()).frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 18) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Level")
        .accessibilityValue("\(Int((model.level * 100).rounded())) percent")
    }
}

/// Settings → Trackpad Edges.
struct EdgeSliderSettings: View {
    @AppStorage(EdgeSliderService.enabledKey) private var enabled = true
    @AppStorage(EdgeSliderService.topKey) private var top = EdgeAction.brightness.rawValue
    @AppStorage(EdgeSliderService.bottomKey) private var bottom = EdgeAction.volume.rawValue
    @AppStorage(EdgeSliderService.bandKey) private var band = 0.10
    @AppStorage(EdgeSliderService.sensitivityKey) private var sensitivity = 1.3
    @AppStorage(EdgeSliderService.hapticsKey) private var haptics = true
    @State private var service = EdgeSliderService.shared

    var body: some View {
        Form {
            Section {
                Toggle("Slide along a trackpad edge to adjust", isOn: $enabled)
                    .accessibilityIdentifier("edges-enabled")
                if enabled, !service.isAvailable {
                    Label("The trackpad's touches can't be read on this Mac.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if enabled {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        LabeledContent("Status") {
                            if service.isReady {
                                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Label("Move a finger around the trackpad once to start", systemImage: "hand.point.up.left").foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("edges-status")
                    }
                }
                Picker("Top edge", selection: $top) {
                    ForEach(EdgeAction.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .accessibilityIdentifier("edges-top")
                Picker("Bottom edge", selection: $bottom) {
                    ForEach(EdgeAction.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .accessibilityIdentifier("edges-bottom")
            } footer: {
                Text("Put one finger on the very top or bottom edge of the trackpad and slide right to raise, left to lower. The pointer stays put while you slide and a level bar shows the change. A touch that starts anywhere else, heads into the trackpad, or uses two fingers is ordinary pointing and scrolling.")
            }
            Section {
                HStack {
                    Text("Edge width").frame(width: 130, alignment: .leading)
                    Slider(value: $band, in: 0.05...0.20).accessibilityIdentifier("edges-band")
                    Text("\(Int((band * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Sensitivity").frame(width: 130, alignment: .leading)
                    Slider(value: $sensitivity, in: 0.5...3).accessibilityIdentifier("edges-sensitivity")
                    Text(String(format: "%.1f×", sensitivity)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
                Toggle("Haptic feedback while sliding", isOn: $haptics)
                    .accessibilityIdentifier("edges-haptics")
            } header: {
                Text("Feel")
            } footer: {
                Text("Edge width is how much of the trackpad's height counts as the edge. At 1×, sliding the full width of the trackpad covers the whole range. Brightness applies to the built-in display. Haptics tap at each step and more firmly at the minimum and maximum.")
            }
        }
        .formStyle(.settingsPage)
        .onChange(of: enabled) { service.apply() }
        .onChange(of: top) { service.apply() }
        .onChange(of: bottom) { service.apply() }
        .onChange(of: band) { service.apply() }
    }
}

extension SettingsPane {
    @MainActor static let trackpadEdges = SettingsPane(
        id: "trackpad-edges", title: "Trackpad Edges", symbol: "rectangle.and.hand.point.up.left", tint: .blue,
        subtitle: "Slide along the top or bottom edge of the trackpad for volume and brightness.",
        content: { AnyView(EdgeSliderSettings()) }
    )
}

/// `--edge-selftest`: runs made-up touches through the tracker and logs whether each was read correctly.
enum EdgeSelfTest {
    static func run() {
        func play(_ frames: [(Int, Float, Float)]) -> [EdgeSlideTracker.Event] {
            var tracker = EdgeSlideTracker()
            return frames.compactMap { tracker.frame(fingers: $0.0, x: $0.1, y: $0.2) }
        }
        var failures: [String] = []
        func expect(_ name: String, _ ok: Bool) { if !ok { failures.append(name) } }
        let up = (0...20).map { (1, Float(0.97), Float(0.3) + Float($0) * 0.02) } + [(0, Float(0), Float(0))]
        let slide = play(up)
        expect("high edge slide begins", slide.first == .began(.top))
        expect("high edge slide ends", slide.last == .ended)
        expect("travel is upward", slide.contains { if case .moved(let t) = $0 { t > 0.3 } else { false } })
        expect("low edge slide", play((0...20).map { (1, Float(0.03), Float(0.8) - Float($0) * 0.02) }).first == .began(.bottom))
        expect("inward swipe from the edge is ignored", play((0...20).map { (1, Float(0.97) - Float($0) * 0.03, Float(0.5) + Float($0) * 0.004) }).isEmpty)
        expect("diagonal from the edge is ignored", play((0...20).map { (1, Float(0.97) - Float($0) * 0.02, Float(0.3) + Float($0) * 0.02) }).isEmpty)
        expect("touch in the middle is ignored", play((0...20).map { (1, Float(0.5), Float(0.3) + Float($0) * 0.02) }).isEmpty)
        expect("two-finger scroll at the edge is ignored", play((0...20).map { (2, Float(0.97), Float(0.3) + Float($0) * 0.02) }).isEmpty)
        expect("a tap at the edge is ignored", play([(1, 0.97, 0.5), (1, 0.97, 0.505), (0, 0, 0)]).isEmpty)
        let joined = play((0...8).map { (1, Float(0.97), Float(0.3) + Float($0) * 0.02) } + [(2, 0.97, 0.5), (2, 0.9, 0.6), (1, 0.97, 0.7), (1, 0.97, 0.9)])
        expect("a second finger ends the slide and it does not resume", joined.last == .ended)
        NSLog("edge-selftest: %@ %@", failures.isEmpty ? "PASS" : "FAIL", failures.joined(separator: "; "))
    }
}
