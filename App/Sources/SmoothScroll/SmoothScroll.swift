import AppKit
import CoreGraphics
import Observation

/// Makes a mouse wheel scroll the way a trackpad or an Apple mouse does: each notch is turned into a short, gentle
/// glide instead of a hard jump. The trackpad and Apple's own mice are not touched.
///
/// Wheel events are caught before the app sees them (an event tap, using the Accessibility access the other
/// window features use), swallowed, and re-issued as a stream of small pixel-based scrolls that ease out.
@MainActor
@Observable
final class SmoothScroll {
    static let shared = SmoothScroll()

    static let enabledKey = "smoothScrollEnabled"
    static let speedKey = "smoothScrollSpeed"
    static let responseKey = "smoothScrollResponse"
    static let coastKey = "smoothScrollCoast"
    static let excludedKey = "smoothScrollExcluded"

    /// Stamped on the scrolls this feature generates, so its own tap passes them through.
    private static let marker: Int64 = 0x534D_5343   // "SMSC"

    // Settings, stored here so views update (and written to defaults).
    var enabled: Bool { didSet { defaults.set(enabled, forKey: Self.enabledKey); sync() } }
    /// 0...100: how far each wheel notch carries.
    var speed: Double { didSet { defaults.set(speed, forKey: Self.speedKey) } }
    /// 0...100: how quickly the glide catches up with the wheel.
    var response: Double { didSet { defaults.set(response, forKey: Self.responseKey) } }
    /// 0...100: how far it keeps gliding after the wheel stops.
    var coast: Double { didSet { defaults.set(coast, forKey: Self.coastKey) } }
    private(set) var excluded: [String]

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var ticker: Timer?
    /// Pixels still to be delivered on each axis, and where they should be delivered.
    @ObservationIgnored private var remaining = CGVector.zero
    @ObservationIgnored private var location = CGPoint.zero
    @ObservationIgnored private var carry = CGVector.zero
    @ObservationIgnored private var frontBundle: String?

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        speed = d.object(forKey: Self.speedKey) != nil ? d.double(forKey: Self.speedKey) : 40
        response = d.object(forKey: Self.responseKey) != nil ? d.double(forKey: Self.responseKey) : 65
        coast = d.object(forKey: Self.coastKey) != nil ? d.double(forKey: Self.coastKey) : 0
        excluded = d.stringArray(forKey: Self.excludedKey) ?? []
    }

    @ObservationIgnored private var routed = false
    private var tapRunning: Bool { routed || tap != nil }
    var isRunning: Bool { tapRunning }

    /// Feeds three plain wheel notches straight to the smoother and lets it run (testing only; see `--smoothscroll-log`).
    func selfTest() {
        for _ in 0..<3 {
            if let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0) {
                _ = handle(type: .scrollWheel, event: event)
            }
        }
    }

    // MARK: Apps to leave alone

    func addExcluded(_ bundleID: String) {
        guard !excluded.contains(bundleID) else { return }
        excluded.append(bundleID)
        defaults.set(excluded, forKey: Self.excludedKey)
    }

    func removeExcluded(_ bundleID: String) {
        excluded.removeAll { $0 == bundleID }
        defaults.set(excluded, forKey: Self.excludedKey)
    }

    // MARK: Lifecycle

    func sync() {
        if enabled, !tapRunning { start() } else if !enabled, tapRunning { stop() }
    }

    private func start() {
        guard AXIsProcessTrusted() else { return }
        if InputRouter.isEnabled {
            let marker = Self.marker
            // Trackpads, Apple mice, shortcuts with modifiers and this feature's own scrolls never leave the router's
            // thread: only a plain, unphased wheel notch reaches the main thread.
            let client = InputRouter.Client(
                id: "smooth-scroll", priority: 30,
                wants: { type, event in
                    guard type == .scrollWheel,
                          event.getIntegerValueField(.eventSourceUserData) != marker,
                          event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                          event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0,
                          event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return false }
                    return event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
                },
                handle: { type, event in
                    FeatureMeter.shared.time(.smoothScroll) { SmoothScroll.shared.handle(type: type, event: event) }
                },
                tapWasDisabled: { FeatureMeter.shared.noteTapDisabled(.smoothScroll) })
            if InputRouter.shared.register(client) { routed = true }
            return
        }
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<SmoothScroll>.fromOpaque(info).takeUnretainedValue()
            let pass = FeatureMeter.shared.time(.smoothScroll) { MainActor.assumeIsolated { service.handle(type: type, event: event) } }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func stop() {
        if routed { InputRouter.shared.unregister("smooth-scroll"); routed = false }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
        ticker?.invalidate()
        ticker = nil
        remaining = .zero
    }

    // MARK: Wheel events

    /// Returns true to let the event through, false when it is being smoothed instead.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.smoothScroll)
            return true
        }
        guard type == .scrollWheel, enabled else { return true }
        if let log = Self.dryRunLog {
            let line = "saw continuous=\(event.getIntegerValueField(.scrollWheelEventIsContinuous)) phase=\(event.getIntegerValueField(.scrollWheelEventScrollPhase)) momentum=\(event.getIntegerValueField(.scrollWheelEventMomentumPhase)) d1=\(event.getDoubleValueField(.scrollWheelEventDeltaAxis1)) marker=\(event.getIntegerValueField(.eventSourceUserData))\n"
            if let h = FileHandle(forWritingAtPath: log + ".trace") ?? { FileManager.default.createFile(atPath: log + ".trace", contents: nil); return FileHandle(forWritingAtPath: log + ".trace") }() {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            }
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return true }
        // Trackpads and Apple's mice send continuous, phased scrolls: those already glide.
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return true }
        if event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0 || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return true }
        // Zoom, shortcuts and the like use the wheel with a modifier: leave those exactly as they are.
        if !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty { return true }
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, excluded.contains(id) { return true }

        let lines = CGVector(dx: event.getDoubleValueField(.scrollWheelEventDeltaAxis2),
                             dy: event.getDoubleValueField(.scrollWheelEventDeltaAxis1))
        guard lines.dx != 0 || lines.dy != 0 else { return true }

        // Distance per notch grows with the speed setting, and with coast (a longer, softer travel).
        let perLine = 30 + speed * 1.5
        let boost = 1 + coast / 100 * 0.8
        remaining.dx += lines.dx * perLine * boost
        remaining.dy += lines.dy * perLine * boost
        location = event.location
        startTicking()
        return false
    }

    private func startTicking() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
            FeatureMeter.shared.time(.smoothScroll) { MainActor.assumeIsolated { SmoothScroll.shared.tick() } }
        }
        RunLoop.main.add(ticker!, forMode: .common)
    }

    private func tick() {
        // Each frame delivers a share of what is left; higher response takes a bigger share, and coast makes the
        // tail longer by shrinking it.
        let share = max(0.04, 0.06 + response / 100 * 0.30) * (1 - coast / 100 * 0.55)
        func step(_ value: inout Double, _ carry: inout Double) -> Int32 {
            guard abs(value) > 0.25 else { value = 0; return 0 }
            let portion = value * share
            let amount = abs(portion) < 0.5 ? (value > 0 ? 0.5 : -0.5) : portion
            value -= amount
            carry += amount
            let whole = carry.rounded(.towardZero)
            carry -= whole
            return Int32(whole)
        }
        var dx = Double(remaining.dx), dy = Double(remaining.dy)
        var cx = Double(carry.dx), cy = Double(carry.dy)
        let x = step(&dx, &cx), y = step(&dy, &cy)
        remaining = CGVector(dx: dx, dy: dy)
        carry = CGVector(dx: cx, dy: cy)
        if x != 0 || y != 0 { post(dx: x, dy: y) }
        if remaining.dx == 0, remaining.dy == 0, x == 0, y == 0 {
            ticker?.invalidate()
            ticker = nil
            carry = .zero
        }
    }

    /// `--smoothscroll-log <file>`: count what would be delivered instead of delivering it (testing only).
    private static let dryRunLog: String? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--smoothscroll-log"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }()
    @ObservationIgnored private var dryFrames = 0
    @ObservationIgnored private var dryPixels = 0

    private func post(dx: Int32, dy: Int32) {
        if let log = Self.dryRunLog {
            dryFrames += 1
            dryPixels += Int(abs(dy)) + Int(abs(dx))
            try? "frames=\(dryFrames) pixels=\(dryPixels)".write(toFile: log, atomically: true, encoding: .utf8)
            return
        }
        // Pixel units, positive deltas scroll content down/right like the wheel delivered them.
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        event.location = location
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event.post(tap: .cghidEventTap)
    }
}
