import AppKit
import ApplicationServices
import os

/// One event tap for the features that watch keys, clicks and the mouse wheel (the Hyper key, Finder cut and paste,
/// typing help, smooth scrolling, the radial menu, the green button), run on its own thread instead of a tap each on the
/// main run loop.
///
/// Each feature gives a quick filter that is safe to call from any thread. An event that no feature wants (most key
/// presses when only the Hyper key is on) is passed along without the main thread ever being touched. When a
/// feature does want it, its handler runs on the main thread as before, but the tap waits for it only briefly: if the
/// main thread is busy, the event goes through unchanged rather than freezing typing.
final class InputRouter: @unchecked Sendable {
    static let shared = InputRouter()
    static let enabledKey = "inputRouterEnabled"
    /// Off turns the router off and each feature uses its own tap again.
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    struct Client {
        let id: String
        /// Lower runs first (the Hyper key adds its modifiers before anything else looks).
        let priority: Int
        /// Safe from any thread: does this feature want the event at all?
        let wants: @Sendable (_ type: CGEventType, _ event: CGEvent) -> Bool
        /// Runs on the main thread. Returns true to let the event through, false to swallow it.
        let handle: @MainActor @Sendable (_ type: CGEventType, _ event: CGEvent) -> Bool
        /// For work that is safe off the main thread (an Accessibility lookup, say): run on the router's own thread
        /// instead of `handle`. It must be quick and thread-safe.
        var inline: (@Sendable (_ type: CGEventType, _ event: CGEvent) -> Bool)? = nil
        /// Told on the main thread when macOS switched the tap off and it was switched back on.
        let tapWasDisabled: @MainActor @Sendable () -> Void
    }

    private let lock = OSAllocatedUnfairLock<[Client]>(initialState: [])
    private var thread: Thread?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private let started = DispatchSemaphore(value: 0)

    /// How long the tap waits for the main thread before letting an event through untouched.
    private static let patience: DispatchTimeInterval = .milliseconds(120)

    var isActive: Bool { tap != nil }

    /// Mach port of the router thread, read once the thread is running, so its own CPU time can be asked for.
    private let threadPort = OSAllocatedUnfairLock<mach_port_t>(initialState: 0)

    /// CPU time (user + system) the router thread has used so far, in nanoseconds.
    func threadCPUNanos() -> UInt64 {
        let port = threadPort.withLock { $0 }
        guard port != 0 else { return 0 }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard status == KERN_SUCCESS else { return 0 }
        let micro = UInt64(info.user_time.seconds + info.system_time.seconds) * 1_000_000 + UInt64(info.user_time.microseconds + info.system_time.microseconds)
        return micro * 1000
    }

    // MARK: Clients

    /// Adds (or replaces) a feature. Returns false when the tap could not be made (no Accessibility access).
    @discardableResult
    func register(_ client: Client) -> Bool {
        lock.withLock { clients in
            clients.removeAll { $0.id == client.id }
            clients.append(client)
            clients.sort { $0.priority < $1.priority }
        }
        return ensureTap()
    }

    func unregister(_ id: String) {
        let empty = lock.withLock { clients -> Bool in
            clients.removeAll { $0.id == id }
            return clients.isEmpty
        }
        if empty { teardown() }
    }

    // MARK: The tap

    private func ensureTap() -> Bool {
        if tap != nil { return true }
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "fluence.input-router"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        started.wait()
        if tap == nil { self.thread = nil; return false }
        return true
    }

    private func run() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseUp.rawValue) | CGEventMask(1 << CGEventType.otherMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseUp.rawValue) | CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let router = Unmanaged<InputRouter>.fromOpaque(info).takeUnretainedValue()
            return router.route(type: type, event: event) ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            started.signal()
            return
        }
        let loopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, loopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = loopSource
        runLoop = loop
        threadPort.withLock { $0 = pthread_mach_thread_np(pthread_self()) }
        started.signal()
        CFRunLoopRun()
    }

    private func teardown() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source, let runLoop { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        if let runLoop { CFRunLoopStop(runLoop) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        runLoop = nil
        thread = nil
        threadPort.withLock { $0 = 0 }
    }

    /// Runs on the router thread for every key press, key release and click. True lets the event through.
    private func route(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            let clients = lock.withLock { $0 }
            DispatchQueue.main.async { for client in clients { MainActor.assumeIsolated { client.tapWasDisabled() } } }
            return true
        }
        FeatureMeter.shared.note(.inputRouter)
        let clients = lock.withLock { $0 }
        for client in clients where client.wants(type, event) {
            let verdict = client.inline?(type, event) ?? Self.runOnMain(client, type: type, event: event)
            if verdict == false { return false }
        }
        return true
    }

    /// pending → running (the main thread picked it up) or abandoned (the tap stopped waiting). Once running, the tap
    /// waits for it to finish, so the event is never used after the tap returns.
    private final class Gate: @unchecked Sendable {
        private enum State { case pending, running, abandoned }
        private let lock = NSLock()
        private var state = State.pending
        private var verdict = true
        func tryStart() -> Bool { lock.lock(); defer { lock.unlock() }; guard state == .pending else { return false }; state = .running; return true }
        func tryAbandon() -> Bool { lock.lock(); defer { lock.unlock() }; guard state == .pending else { return false }; state = .abandoned; return true }
        func finish(_ value: Bool) { lock.lock(); verdict = value; lock.unlock() }
        var result: Bool { lock.lock(); defer { lock.unlock() }; return verdict }
    }

    private static func runOnMain(_ client: Client, type: CGEventType, event: CGEvent) -> Bool {
        let gate = Gate()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let unsafeEvent = event
        DispatchQueue.main.async {
            if gate.tryStart() { gate.finish(MainActor.assumeIsolated { client.handle(type, unsafeEvent) }) }
            done.signal()
        }
        if done.wait(timeout: .now() + patience) == .timedOut {
            // Main is busy: let the event through rather than hold up typing. If it already started, wait it out.
            if gate.tryAbandon() { return true }
            done.wait()
        }
        return gate.result
    }
}
