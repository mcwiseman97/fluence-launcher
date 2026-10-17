import AppKit
import ApplicationServices
import FluenceTools
import Observation
import os

/// The Hyper key: one key (Caps Lock by default) that acts as ⌃⌥⇧⌘ held together, so it can start shortcuts
/// no other app uses. A quick tap can do something else, such as Escape.
///
/// How it works: macOS is told (`hidutil`) to send the chosen key as F18, which nothing uses. An event tap
/// watches F18, swallows it, and adds ⌃⌥⇧⌘ to every key pressed while it is held. The tap needs the
/// Accessibility permission. The remapping is removed when the app quits.
@MainActor
@Observable
final class HyperKeyService {
    static let shared = HyperKeyService()

    static let enabledKey = "hyperKeyEnabled"
    static let sourceKey = "hyperKeySource"
    static let tapKey = "hyperKeyTapAction"
    private static let hyperFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    enum Status: Equatable {
        case off
        case needsPermission
        case active
        case failed(String)
    }

    private(set) var status = Status.off
    /// True while the Hyper key is physically held (shown in Settings so it can be tested).
    private(set) var isHeld = false

    /// Shortcuts that use all four modifiers, by key code. Pressed with Hyper held they run directly,
    /// without depending on the system's own hot key dispatch seeing the modified event.
    @ObservationIgnored var actions: [UInt16: () -> Void] = [:]

    @ObservationIgnored private var machine = HyperKeyMachine()
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var swallowedKeyUps: Set<Int64> = []
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var mappingApplied = false

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var sourceKey: HyperSource {
        UserDefaults.standard.string(forKey: Self.sourceKey).flatMap(HyperSource.init(rawValue:)) ?? .capsLock
    }
    var tapAction: HyperTapAction {
        UserDefaults.standard.string(forKey: Self.tapKey).flatMap(HyperTapAction.init(rawValue:)) ?? .escape
    }

    // MARK: Applying settings

    /// Makes the running state match Settings. Safe to call any time.
    func apply() {
        retryTask?.cancel()
        guard isEnabled else {
            stopTap()
            removeMapping()
            status = .off
            return
        }
        // The tap comes first: remapping Caps Lock with nothing listening would leave the key dead.
        if !tapRunning, !startTap() {
            removeMapping()
            requestPermissions()
            status = .needsPermission
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.apply()
            }
            return
        }
        if let message = applyMapping() {
            status = .failed(message)
        } else {
            status = .active
        }
    }

    /// Called when the app quits so Caps Lock goes back to normal.
    func shutdown() {
        stopTap()
        removeMapping()
    }

    // MARK: Key remapping

    private func hidutil(_ arguments: [String]) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hidutil")
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return (false, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    private func currentMapping() -> [HIDKeyMapping.Pair] {
        HIDKeyMapping.parse(hidutil(["property", "--get", "UserKeyMapping"]).output)
    }

    /// Adds Hyper to whatever remapping the user already has. Returns an error message on failure.
    private func applyMapping() -> String? {
        let merged = HIDKeyMapping.adding(sourceKey, to: currentMapping())
        let result = hidutil(["property", "--set", HIDKeyMapping.json(for: merged)])
        mappingApplied = result.ok
        return result.ok ? nil : "macOS refused the key remapping."
    }

    private func removeMapping() {
        let existing = currentMapping()
        let cleaned = HIDKeyMapping.removingHyper(from: existing)
        guard cleaned.count != existing.count else { mappingApplied = false; return }
        _ = hidutil(["property", "--set", HIDKeyMapping.json(for: cleaned)])
        mappingApplied = false
    }

    // MARK: Event tap

    private func requestPermissions() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
    }

    @ObservationIgnored private let hyperActive = OSAllocatedUnfairLock(initialState: false)
    @ObservationIgnored private var routed = false
    private var tapRunning: Bool { routed || tap != nil }

    /// Through the shared input router when it is on: the router only wakes the main thread for the Hyper key itself,
    /// the keys pressed while it is held, and the releases still owed. Otherwise this feature's own tap.
    private func startTap() -> Bool {
        if InputRouter.isEnabled {
            let trigger = HIDKeyMapping.f18KeyCode
            let active = hyperActive
            let client = InputRouter.Client(
                id: "hyper", priority: 0,
                wants: { type, event in
                    (type == .keyDown || type == .keyUp) && (event.getIntegerValueField(.keyboardEventKeycode) == trigger || active.withLock { $0 })
                },
                handle: { [weak self] type, event in
                    guard let self else { return true }
                    return FeatureMeter.shared.time(.hyperKey) { self.handle(type: type, event: event) }
                },
                tapWasDisabled: { [weak self] in self?.routerTapDisabled() })
            guard InputRouter.shared.register(client) else { return false }
            routed = true
            machine = HyperKeyMachine()
            return true
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<HyperKeyService>.fromOpaque(info).takeUnretainedValue()
            let keep = FeatureMeter.shared.time(.hyperKey) { MainActor.assumeIsolated { service.handle(type: type, event: event) } }
            return keep ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        machine = HyperKeyMachine()
        return true
    }

    private func routerTapDisabled() {
        FeatureMeter.shared.noteTapDisabled(.hyperKey)
        machine.reset()
        isHeld = false
        swallowedKeyUps = []
        hyperActive.withLock { $0 = false }
    }

    private func stopTap() {
        if routed { InputRouter.shared.unregister("hyper"); routed = false }
        hyperActive.withLock { $0 = false }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
        machine.reset()
        isHeld = false
        swallowedKeyUps = []
    }

    /// Returns false to swallow the event.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        let verdict = handleCore(type: type, event: event)
        let active = machine.isHeld || !swallowedKeyUps.isEmpty
        hyperActive.withLock { $0 = active }
        return verdict
    }

    private func handleCore(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.hyperKey)
            // Key-ups that arrived while the tap was off were never seen, so the Hyper key can't be trusted to still be
            // held. Forgetting it is better than leaving every key looking like ⌃⌥⇧⌘.
            machine.reset()
            isHeld = false
            swallowedKeyUps = []
            return true
        }
        guard type == .keyDown || type == .keyUp else { return true }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isDown = type == .keyDown
        let time = TimeInterval(event.timestamp) / 1_000_000_000

        // The key-up of a key already handled as a Hyper shortcut is swallowed too.
        if !isDown, swallowedKeyUps.remove(keyCode) != nil { return false }

        // Nobody holds Hyper for this long: its release was lost, so stop adding modifiers to what is typed.
        if machine.expireIfStale(now: time) { isHeld = false }
        let output = machine.handle(keyCode: keyCode, isDown: isDown, time: time)
        isHeld = machine.isHeld
        switch output {
        case .swallow:
            return false
        case .tap:
            DispatchQueue.main.async { self.performTapAction() }
            return false
        case .passThrough:
            return true
        case .addHyper:
            event.flags.formUnion(Self.hyperFlags)
            if isDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0, let action = actions[UInt16(keyCode)] {
                swallowedKeyUps.insert(keyCode)
                DispatchQueue.main.async { action() }
                return false
            }
            return true
        }
    }

    private func performTapAction() {
        switch tapAction {
        case .nothing:
            break
        case .escape:
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cgSessionEventTap)
            }
        case .launcher:
            AppDelegate.shared?.toggleLauncher()
        }
    }
}
