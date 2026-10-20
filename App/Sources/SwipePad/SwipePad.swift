import AppKit
import ApplicationServices
import Carbon.HIToolbox
import FluenceTools
import Observation
import SwiftUI

// Swipe Pad (spike): the whole trackpad becomes a QWERTY keyboard you trace across with one finger. This first cut
// shows the finger's trail and the key under it, decodes each stroke into a word (SwipeDecoder) and types it.
//
// While it is on, the pointer is frozen and clicks and scrolling are swallowed, so every way out matters:
// Esc, the shortcut again, three idle seconds, a watchdog thread that lets go if the app stops responding,
// secure input appearing, nonsensical touch readings, and quitting or crashing.

// MARK: - Keyboard layout

/// Three staggered QWERTY rows and a row of punctuation and editing keys below them, laid over the trackpad: the
/// finger's place on the pad is the place on the keyboard.
enum SwipeKeyboard {
    struct Key: Identifiable {
        let letter: Character
        /// Centre and size in the keyboard's own 0…1 space, with y counted down from the top.
        let centerX: Double, centerY: Double, width: Double, height: Double
        var id: Character { letter }
    }

    static let rows = ["QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM"]
    private static let offsets: [Double] = [0, 0.5, 1.5]
    static let letterRowHeight = 0.26
    /// Where the bottom row starts.
    static let bottomTop = 0.78
    /// Backspace takes back the last word (or one character), and return starts a new line.
    static let symbols: [Character] = [",", ".", "?", "!", "'", "⌫", "↵"]

    /// The letters only: what a swiped word is made of.
    static let keys: [Key] = rows.enumerated().flatMap { row, letters in
        letters.enumerated().map { column, letter in
            Key(letter: letter, centerX: (offsets[row] + Double(column) + 0.5) / 10,
                centerY: (Double(row) + 0.5) * letterRowHeight, width: 0.1, height: letterRowHeight)
        }
    }
    static let bottomKeys: [Key] = symbols.enumerated().map { column, symbol in
        Key(letter: symbol, centerX: (Double(column) + 0.5) / Double(symbols.count), centerY: bottomTop + (1 - bottomTop) / 2,
            width: 1 / Double(symbols.count), height: 1 - bottomTop)
    }
    /// Every key that is drawn.
    static let drawn: [Key] = keys + bottomKeys

    /// The key nearest the point (x across, y down from the top, both 0…1): its row first, then the closest in that row.
    static func key(atX x: Double, y: Double) -> Character {
        if y >= bottomTop { return bottomKeys.min { abs($0.centerX - x) < abs($1.centerX - x) }?.letter ?? "." }
        let row = min(max(Int(y / letterRowHeight), 0), rows.count - 1)
        let candidates = keys.filter { rows[row].contains($0.letter) }
        return candidates.min { abs($0.centerX - x) < abs($1.centerX - x) }?.letter ?? "A"
    }
}

// MARK: - What is on screen

@MainActor
@Observable
final class SwipePadModel {
    struct Point { var x: Double; var y: Double; var time: Double; var strokeStart: Bool }
    struct Snapshot {
        var trail: [Point]
        var finger: Point?
        var key: Character?
        var idleFor: Double
        var candidates: [String]
        var candidateAge: Double
        var inking: Bool
        var needsPress: Bool
        var drawsPointer: Bool
        var usingMouse: Bool
    }

    /// Seconds the trail stays visible.
    static let trailLife = 1.4

    private(set) var trail: [Point] = []
    private(set) var finger: Point?
    private(set) var key: Character?
    /// The words the last stroke could have meant, best first (the first is what was typed), and when.
    var needsPress = true
    /// True while a mouse, not the trackpad, is driving.
    var usingMouse = false
    /// Draws its own dot for the finger when the real pointer isn't following it.
    var drawsPointer = false
    private(set) var candidates: [String] = []
    private(set) var candidatesTime = 0.0
    private(set) var lastTouch = ProcessInfo.processInfo.systemUptime
    private var startNext = true

    func reset() {
        trail = []; finger = nil; key = nil; startNext = true; candidates = []; isInking = false; usingMouse = false
        lastTouch = ProcessInfo.processInfo.systemUptime
    }

    /// `x` runs across from the left and `y` up from the bottom, as the trackpad reports them.
    /// True while a word is being written, so the trail and finger are drawn as ink rather than as hovering.
    private(set) var isInking = false

    func setInking(_ value: Bool) { isInking = value }

    /// Keeps only the last point of a hover, so the finger and key show but no trail builds up.
    func add(fingers: Int, x: Float, y: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        guard fingers > 0 else {
            finger = nil; key = nil; startNext = true; isInking = false
            return
        }
        usingMouse = false
        place(x: min(max(Double(x), 0), 1), y: min(max(1 - Double(y), 0), 1))
    }

    /// Puts the finger (or mouse) at a spot on the keyboard: 0…1 across and 0…1 down.
    func place(x kx: Double, y ky: Double, sticky: Bool = true) {
        let now = ProcessInfo.processInfo.systemUptime
        lastTouch = now
        let point = Point(x: kx, y: ky, time: now, strokeStart: startNext)
        startNext = false
        finger = point
        // The key under the finger holds on a little past its edge, so it doesn't flicker between neighbours.
        let hit = SwipeKeyboard.key(atX: kx, y: ky)
        if sticky, let current = key, current != hit, let held = SwipeKeyboard.drawn.first(where: { $0.letter == current }),
           abs(kx - held.centerX) < held.width / 2 * 1.3, abs(ky - held.centerY) < held.height / 2 * 1.2 {
            // stay on the current key
        } else {
            key = hit
        }
        guard isInking else { return }
        trail.append(point)
        trail.removeAll { now - $0.time > Self.trailLife }
        if trail.count > 400 { trail.removeFirst(trail.count - 400) }
    }

    /// Starts the trail at the point where the press happened.
    func begin(at point: Point) {
        trail = [Point(x: point.x, y: point.y, time: ProcessInfo.processInfo.systemUptime, strokeStart: true)]
        startNext = false
    }

    func show(candidates words: [String]) {
        candidates = words
        candidatesTime = ProcessInfo.processInfo.systemUptime
    }

    func snapshot() -> Snapshot {
        let now = ProcessInfo.processInfo.systemUptime
        return Snapshot(trail: trail.filter { now - $0.time <= Self.trailLife }, finger: finger, key: key, idleFor: finger == nil ? now - lastTouch : 0,
                        candidates: candidates, candidateAge: now - candidatesTime, inking: isInking, needsPress: needsPress, drawsPointer: drawsPointer, usingMouse: usingMouse)
    }
}

// MARK: - The safety net

enum SwipeExit: Sendable {
    case user, escape, idle, unresponsive, tapDisabled, secureInput, badTouches, disabled, quit

    /// What to tell the person, when the exit wasn't their own doing.
    var message: String? {
        switch self {
        case .user, .escape, .quit, .disabled: nil
        case .idle: "Left swipe mode: no touch for \(Int(SwipeGuard.idleLimit)) seconds."
        case .unresponsive: "Left swipe mode: Fluence stopped responding for a moment, so the pointer was released."
        case .tapDisabled: "Left swipe mode: macOS paused Fluence's input watcher."
        case .secureInput: "Left swipe mode: a password field took over the keyboard."
        case .badTouches: "Left swipe mode: the trackpad's readings looked wrong."
        }
    }
}

/// Holds the pointer still, swallows clicks and scrolling, hears Esc, and keeps watch on its own thread so a stuck
/// main thread can never leave the pointer frozen. Everything here is safe to call from any thread, in any order.
final class SwipeGuard: @unchecked Sendable {
    static let shared = SwipeGuard()
    static let idleLimit = 5.0
    /// The watchdog lets go this long after the main thread last checked in.
    private static let stallLimit = 1.5

    private let lock = NSLock()
    private var engaged = false
    private var lastTouch = 0.0, heartbeat = 0.0
    private var tap: CFMachPort?
    private var tapLoop: CFRunLoop?
    private var watchdog: DispatchSourceTimer?
    private var userKey = false
    /// Stamped on the keys Swipe Pad types itself, so they aren't mistaken for the person typing.
    static let marker: Int64 = 0x5357_4950
    /// Called, off the main thread, when the guard let go by itself or Esc was pressed. Not for exits the owner asked for.
    var onExit: (@Sendable (SwipeExit) -> Void)?
    /// Called, off the main thread, when the trackpad is pressed down to click (the click itself is swallowed).
    var onPress: (@Sendable () -> Void)?
    enum MouseEvent: Sendable { case moved, down, up }
    /// Called, off the main thread, for a mouse (not the trackpad): where its pointer is (screen coordinates, origin top left)
    /// as it moves, and the left button going down and up.
    var onMouse: (@Sendable (MouseEvent, Double, Double) -> Void)?
    private var lastFinger = 0.0

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    var isEngaged: Bool { lock.lock(); defer { lock.unlock() }; return engaged }
    var idleFor: Double { lock.lock(); defer { lock.unlock() }; return Self.now - lastTouch }

    /// True if the person pressed a key (other than Esc) since this was last asked.
    func takeUserKey() -> Bool { lock.lock(); defer { lock.unlock() }; let value = userKey; userKey = false; return value }

    func fingerSeen() { lock.lock(); lastFinger = Self.now; lock.unlock() }
    /// Seconds since a finger was last on the trackpad. A pointer that is still coasting just after a lift is the trackpad's, not a mouse.
    var sinceFinger: Double { lock.lock(); defer { lock.unlock() }; return Self.now - lastFinger }
    private var isMouse: Bool { TrackpadTouches.shared.fingers == 0 && sinceFinger > 0.15 }

    func touched() { lock.lock(); lastTouch = Self.now; lock.unlock() }
    func beat() { lock.lock(); heartbeat = Self.now; lock.unlock() }

    /// Freezes the pointer and starts the watch. False (and nothing frozen) when the input watcher can't be made,
    /// since without it Esc could not be heard.
    func engage() -> Bool {
        guard !isEngaged else { return true }
        _ = Self.installCrashRelease
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in runTap(ready) }
        thread.name = "SwipePad input watcher"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
        lock.lock()
        guard tap != nil else { lock.unlock(); return false }
        engaged = true
        lastTouch = Self.now
        heartbeat = Self.now
        lock.unlock()
        CGAssociateMouseAndMouseCursorPosition(0)
        startWatchdog()
        return true
    }

    /// Lets everything go. Safe to repeat; true only for the call that actually ended it.
    @discardableResult
    func disengage() -> Bool {
        lock.lock()
        let wasEngaged = engaged
        engaged = false
        let port = tap, loop = tapLoop, dog = watchdog
        tap = nil; tapLoop = nil; watchdog = nil
        lock.unlock()
        if wasEngaged { CGAssociateMouseAndMouseCursorPosition(1) }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let loop { CFRunLoopStop(loop) }
        dog?.cancel()
        return wasEngaged
    }

    /// Ends the session from any thread and tells the owner why.
    func trip(_ reason: SwipeExit) {
        if disengage() { onExit?(reason) }
    }

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "swipepad.watchdog", qos: .userInteractive))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            lock.lock(); let live = engaged, beat = heartbeat, touch = lastTouch; lock.unlock()
            guard live else { return }
            let now = Self.now
            if now - beat > Self.stallLimit { trip(.unresponsive) }
            // The main thread ends an idle session itself after `idleLimit`; this is the backstop for when it can't.
            else if now - touch > Self.idleLimit + Self.stallLimit { trip(.idle) }
        }
        lock.lock(); watchdog = timer; lock.unlock()
        timer.resume()
    }

    private func runTap(_ ready: DispatchSemaphore) {
        func bit(_ type: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(type.rawValue) }
        let mask = [CGEventType.keyDown, .keyUp, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                    .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                    .scrollWheel].reduce(CGEventMask(0)) { $0 | bit($1) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SwipeGuard>.fromOpaque(info).takeUnretainedValue().filter(type, event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            ready.signal()
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        lock.lock(); tap = port; tapLoop = loop; lock.unlock()
        ready.signal()
        CFRunLoopRun()
        CFRunLoopRemoveSource(loop, source, .commonModes)
        CFMachPortInvalidate(port)
    }

    /// Runs on the watcher thread for every event of interest. Returning nil swallows it.
    fileprivate func filter(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            trip(.tapDisabled)
            return pass
        }
        guard isEngaged else { return pass }
        switch type {
        case .keyDown, .keyUp:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) else {
                if type == .keyDown, event.getIntegerValueField(.eventSourceUserData) != Self.marker { lock.lock(); userKey = true; lock.unlock() }
                return pass
            }
            if type == .keyDown { trip(.escape) }
            return nil
        case .leftMouseDown:
            // A click while a finger is on the trackpad is the firm press; otherwise it is a mouse button.
            if isMouse { touched(); onMouse?(.down, event.location.x, event.location.y) } else { onPress?() }
            return nil
        case .leftMouseUp:
            if isMouse { onMouse?(.up, event.location.x, event.location.y) }
            return nil
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if isMouse {
                touched()
                onMouse?(.moved, event.location.x, event.location.y)
            }
            return nil
        default:
            return nil
        }
    }

    /// If the process ends in any way, give the pointer back. Best effort on the fatal-signal path.
    private static let installCrashRelease: Void = {
        atexit { CGAssociateMouseAndMouseCursorPosition(1) }
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE] {
            signal(number) { received in
                CGAssociateMouseAndMouseCursorPosition(1)
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }()
}

/// Touch frames arrive on the trackpad's own thread; this hands them to the main thread in order, without a hop per frame.
private final class SwipeInbox: @unchecked Sendable {
    struct Sample { var fingers: Int; var x: Float; var y: Float }
    private let lock = NSLock()
    private var samples: [Sample] = []
    private var scheduled = false

    /// True when the caller should schedule a drain.
    func push(_ sample: Sample) -> Bool {
        lock.lock(); defer { lock.unlock() }
        samples.append(sample)
        if samples.count > 128 { samples.removeFirst(samples.count - 128) }
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    func drain() -> [Sample] {
        lock.lock(); defer { lock.unlock() }
        scheduled = false
        defer { samples = [] }
        return samples
    }
}

/// Mouse events arrive on the input watcher's thread; this hands them to the main thread in order, adding up
/// consecutive movement so a fast mouse doesn't flood it.
private final class SwipeMouseInbox: @unchecked Sendable {
    struct Item { var kind: SwipeGuard.MouseEvent; var x: Double; var y: Double }
    private let lock = NSLock()
    private var items: [Item] = []
    private var scheduled = false

    func push(_ item: Item) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if item.kind == .moved, let last = items.last, last.kind == .moved {
            items[items.count - 1] = item
        } else {
            items.append(item)
        }
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    func drain() -> [Item] {
        lock.lock(); defer { lock.unlock() }
        scheduled = false
        defer { items = [] }
        return items
    }
}

// MARK: - The feature

@MainActor
@Observable
final class SwipePadService {
    static let shared = SwipePadService()
    static let enabledKey = "swipePadEnabled"
    static let toggleShortcutID = "swipepad:toggle"
    static var shortcutTitles: [String: String] { [toggleShortcutID: String(localized: "Swipe Pad: Enter or leave")] }

    private(set) var isActive = false
    /// Why the last attempt was refused, or why the last session ended on its own.
    private(set) var notice: String?
    @ObservationIgnored let model = SwipePadModel()
    @ObservationIgnored private var panel: SwipePadPanel?
    @ObservationIgnored private var observer: Int?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var stroke: [(x: Double, y: Double)] = []
    @ObservationIgnored private var strokeCancelled = false
    /// Where the pointer was when swipe mode began, so it can be put back.
    @ObservationIgnored private var savedPointer: CGPoint?
    @ObservationIgnored private var glidingPointer: CGPoint?
    /// Where the finger has been just before a press, so the word can start where it was aimed rather than where the press nudged it.
    @ObservationIgnored private var recent: [(x: Double, y: Double, time: Double)] = []
    /// What was last typed, so punctuation can join the word before it and Backspace can take a word back.
    @ObservationIgnored private var lastTyped = 0
    @ObservationIgnored private var lastSpaced = false
    @ObservationIgnored private var capitalizeNext = false
    nonisolated static let sizeKey = "swipePadSize"
    static let mouseKey = "swipePadMouse"
    /// How far the pointer travels per movement of the mouse, as a multiple of normal (1 is the Mac's own speed).
    static let mouseSpeedKey = "swipePadMouseSpeed"
    private var mouseSpeed: Double { min(max(UserDefaults.standard.object(forKey: Self.mouseSpeedKey) as? Double ?? 1, 0.3), 3) }
    /// Where the mouse pointer is, after the speed adjustment (screen coordinates, origin top left).
    @ObservationIgnored private var mousePoint: CGPoint?
    private var usesMouse: Bool { UserDefaults.standard.object(forKey: Self.mouseKey) as? Bool ?? true }
    /// Where the mouse is on the keyboard (0…1 across and down); set by its first movement.
    @ObservationIgnored private var mouse: (x: Double, y: Double)?
    @ObservationIgnored private var mouseHeld = false
    /// True while a mouse is in use and its pointer is free; the trackpad takes the pointer back when a finger lands.
    @ObservationIgnored private var mouseDriven = false
    nonisolated private static let mouseInbox = SwipeMouseInbox()
    nonisolated static var sizeScale: Double { min(max(UserDefaults.standard.object(forKey: sizeKey) as? Double ?? 0.75, 0.5), 1) }
    static let followKey = "swipePadPointerFollows"
    private var followsFinger: Bool { UserDefaults.standard.object(forKey: Self.followKey) as? Bool ?? true }
    /// Test runs decode and log but type nothing.
    @ObservationIgnored var dryRun = false
    static let spaceKey = "swipePadSpaceAfterWord"
    /// "press": a word starts when the trackpad is clicked on its first letter. "touch": it starts as soon as a finger lands.
    static let startKey = "swipePadStart"
    /// How much of each trackpad edge is left out of the keyboard, because a finger can't reach or be read right at
    /// the rim: the keyboard's left and right keys are reached before the finger runs out of pad.
    nonisolated static let reachKey = "swipePadReach"
    nonisolated static var reach: Double { min(max(UserDefaults.standard.object(forKey: reachKey) as? Double ?? 0.07, 0), 0.15) }
    private var needsPress: Bool { (UserDefaults.standard.string(forKey: Self.startKey) ?? "press") == "press" }
    private var addsSpace: Bool { UserDefaults.standard.object(forKey: Self.spaceKey) as? Bool ?? true }
    nonisolated private static let inbox = SwipeInbox()

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? false }

    func shortcutActions() -> [String: () -> Void] {
        [Self.toggleShortcutID: { SwipePadService.shared.toggle() }]
    }

    /// Gives the toggle a starting combination the first time, when nothing else uses it.
    func seedShortcut() {
        let key = "swipePadShortcutSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let store = ShortcutStore.shared
        if store.map.bindings[Self.toggleShortcutID] == nil {
            store.set(Shortcut(keyCode: 1, modifiers: [.control, .option]), for: Self.toggleShortcutID)    // ⌃⌥S
        }
    }

    func toggle() {
        if isActive { finish(.user) } else { enter() }
    }

    /// Why swipe mode can't start right now, or nil when it can.
    func obstacle() -> String? {
        if IsSecureEventInputEnabled() {
            return "A password field has the keyboard (secure input is on), so Esc could not be heard. Swipe Pad stays off until it is released."
        }
        if !AXIsProcessTrusted() {
            return "Fluence needs Accessibility access to hold the pointer and hear Esc. Allow it in System Settings → Privacy & Security → Accessibility."
        }
        return nil
    }

    func enter(ignoringSetting: Bool = false) {
        guard !isActive else { return }
        guard isEnabled || ignoringSetting else { notice = "Turn Swipe Pad on in Settings first."; NSSound.beep(); return }
        if let obstacle = obstacle() { notice = obstacle; NSSound.beep(); return }
        guard TrackpadTouches.shared.start() else {
            TrackpadTouches.shared.stop()
            notice = "The trackpad's touches can't be read on this Mac."
            NSSound.beep()
            return
        }
        session += 1
        let mine = session
        SwipeGuard.shared.onExit = { reason in
            DispatchQueue.main.async { MainActor.assumeIsolated { SwipePadService.shared.guardLetGo(reason, session: mine) } }
        }
        guard SwipeGuard.shared.engage() else {
            SwipeGuard.shared.onExit = nil
            TrackpadTouches.shared.stop()
            notice = "Fluence couldn't watch the keyboard and pointer. Check Privacy & Security → Accessibility and Input Monitoring."
            NSSound.beep()
            return
        }
        notice = nil
        let here = NSEvent.mouseLocation
        savedPointer = CGPoint(x: here.x, y: (NSScreen.screens.first?.frame.height ?? 0) - here.y)
        model.reset()
        stroke = []; strokeCancelled = false
        recent = []; lastTyped = 0; lastSpaced = false; capitalizeNext = false
        mouse = nil; mouseHeld = false; mouseDriven = false; mousePoint = nil
        if usesMouse {
            SwipeGuard.shared.onMouse = { (kind: SwipeGuard.MouseEvent, x: Double, y: Double) in SwipePadService.receiveMouse(kind, x, y) }
        } else {
            SwipeGuard.shared.onMouse = nil
        }
        _ = SwipeGuard.shared.takeUserKey()
        model.needsPress = needsPress
        model.drawsPointer = !followsFinger
        glidingPointer = nil
        SwipeGuard.shared.onPress = { DispatchQueue.main.async { MainActor.assumeIsolated { SwipePadService.shared.pressed(session: mine) } } }
        DispatchQueue.global(qos: .userInitiated).async { SwipeDecoder.shared.load() }
        observer = TrackpadTouches.shared.addObserver { fingers, x, y in SwipePadService.receive(fingers: fingers, x: x, y: y) }
        if panel == nil { panel = SwipePadPanel(model: model) }
        panel?.present()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { SwipePadService.shared.tick() }
        }
        isActive = true
    }

    /// Ends swipe mode: pointer back, touch feed released, overlay gone. Safe to call twice.
    func finish(_ reason: SwipeExit) {
        guard isActive else { return }
        NSLog("swipepad: left swipe mode (%@)", String(describing: reason))
        isActive = false
        SwipeGuard.shared.onExit = nil
        SwipeGuard.shared.onPress = nil
        SwipeGuard.shared.onMouse = nil
        SwipeGuard.shared.disengage()
        if let observer { TrackpadTouches.shared.removeObserver(observer) }
        observer = nil
        TrackpadTouches.shared.stop()
        timer?.invalidate(); timer = nil
        panel?.dismiss()
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0.25
        if let savedPointer, !mouseDriven { CGWarpMouseCursorPosition(savedPointer) }
        savedPointer = nil
        notice = reason.message
    }

    func shutdown() {
        finish(.quit)
        SwipeGuard.shared.disengage()
    }

    /// The setting was turned off, or the shortcut was released.
    func settingChanged() {
        if !isEnabled, isActive { finish(.disabled) }
        ShortcutStore.shared.onChange?()
    }

    private func guardLetGo(_ reason: SwipeExit, session id: Int) {
        guard id == session else { return }
        finish(reason)
    }

    /// Every 0.2 s on the main thread: proves it is alive to the watchdog, re-holds the pointer if anything let it go
    /// (the edge sliders release it when their own slide ends), and ends the session when it should end.
    private func tick() {
        guard isActive else { return }
        SwipeGuard.shared.beat()
        if IsSecureEventInputEnabled() { finish(.secureInput); return }
        if SwipeGuard.shared.idleFor > SwipeGuard.idleLimit { finish(.idle); return }
        if !mouseDriven { CGAssociateMouseAndMouseCursorPosition(0) }
    }

    /// On the trackpad's thread. Sanity-checks the reading, then queues it for the main thread.
    nonisolated static func receive(fingers: Int, x: Float, y: Float) {
        if fingers > 0 {
            // The positions come from a private part of macOS. Readings outside the pad mean it isn't what we think.
            guard x.isFinite, y.isFinite, x > -0.05, x < 1.05, y > -0.05, y < 1.05 else {
                SwipeGuard.shared.trip(.badTouches)
                return
            }
            SwipeGuard.shared.touched()
            SwipeGuard.shared.fingerSeen()
        }
        guard inbox.push(.init(fingers: fingers, x: x, y: y)) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { SwipePadService.shared.flush() } }
    }

    nonisolated static func receiveMouse(_ kind: SwipeGuard.MouseEvent, _ x: Double, _ y: Double) {
        guard mouseInbox.push(.init(kind: kind, x: x, y: y)) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { SwipePadService.shared.flushMouse() } }
    }

    private func flushMouse() {
        for item in Self.mouseInbox.drain() where isActive { handleMouse(item) }
        movePointer()
    }

    /// A mouse keeps its own pointer, moving at its normal speed with no help: the pointer is let go while a mouse is
    /// in use (clicks are still swallowed), and where it is over the keyboard is what counts. Holding the left button
    /// on a key writes, releasing types. A pointer that strays off the keyboard is read as its nearest edge.
    private func handleMouse(_ item: SwipeMouseInbox.Item) {
        guard let panel else { return }
        if !mouseDriven {
            mouseDriven = true
            glidingPointer = nil
            mousePoint = nil
            CGAssociateMouseAndMouseCursorPosition(1)
            // Moving the pointer from here must not pause the mouse for the usual quarter second.
            CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        }
        model.usingMouse = true
        // At normal speed the pointer is left alone. At any other, its movement since the last reading is scaled and the
        // pointer is placed where that puts it.
        var point = CGPoint(x: item.x, y: item.y)
        let speed = mouseSpeed
        if abs(speed - 1) > 0.01, let last = mousePoint {
            let all = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            // `all` is in AppKit coordinates; the pointer's are flipped.
            let bounds = CGRect(x: all.minX, y: primaryHeight - all.maxY, width: all.width, height: all.height)
            point = CGPoint(x: min(max(last.x + (point.x - last.x) * speed, bounds.minX), bounds.maxX - 1),
                            y: min(max(last.y + (point.y - last.y) * speed, bounds.minY), bounds.maxY - 1))
            if item.kind == .moved { CGWarpMouseCursorPosition(point) }
        }
        mousePoint = point
        let spot = panel.keyboardPoint(forPointer: point)
        let x = min(max(spot.x, 0), 1), y = min(max(spot.y, 0), 1)
        let inside = abs(spot.x - x) < 0.03 && abs(spot.y - y) < 0.03
        switch item.kind {
        case .moved:
            mouse = (x, y)
            model.place(x: x, y: y, sticky: false)
            if mouseHeld { stroke.append((x: x, y: y)); if stroke.count > 4000 { mouseHeld = false; stroke = []; model.setInking(false) } }
        case .down:
            // A press that isn't on the keyboard is not a word.
            guard inside else { return }
            mouse = (x, y)
            model.place(x: x, y: y, sticky: false)
            mouseHeld = true
            strokeCancelled = false
            model.setInking(true)
            stroke = [(x: x, y: y)]
            model.begin(at: .init(x: x, y: y, time: ProcessInfo.processInfo.systemUptime, strokeStart: true))
        case .up:
            guard mouseHeld else { return }
            mouseHeld = false
            model.setInking(false)
            let path = stroke
            stroke = []
            if !path.isEmpty { commit(path) }
        }
    }

    /// For the test script: where a point on the keyboard is on screen, and where the mouse is on it.
    func screenPoint(x: Double, y: Double) -> CGPoint? { panel?.pointerPosition(x: x, y: y) }
    var mouseScreenPoint: CGPoint? { mousePoint }
    var mousePosition: (x: Double, y: Double)? { mouse ?? model.finger.map { (x: $0.x, y: $0.y) } }

    private func flush() {
        let margin = Float(Self.reach)
        let span = 1 - 2 * margin
        for raw in Self.inbox.drain() where isActive {
            let sample = SwipeInbox.Sample(fingers: raw.fingers, x: min(max((raw.x - margin) / span, 0), 1), y: min(max((raw.y - margin) / span, 0), 1))
            // In press mode nothing is inked until the pad is clicked; before that the finger only hovers.
            if !needsPressNow { model.setInking(true) }
            if sample.fingers > 0, mouseDriven {
                mouseDriven = false
                mouseHeld = false
                mousePoint = nil
                CGAssociateMouseAndMouseCursorPosition(0)
            }
            model.add(fingers: sample.fingers, x: sample.x, y: sample.y)
            if sample.fingers == 1, !model.isInking, let finger = model.finger {
                recent.append((finger.x, finger.y, ProcessInfo.processInfo.systemUptime))
                if recent.count > 60 { recent.removeFirst(recent.count - 60) }
            } else if sample.fingers != 1 {
                recent = []
            }
            collect(sample)
        }
        movePointer()
    }

    /// The real pointer is the crosshair: it follows the finger over the keyboard. It glides in from wherever it was
    /// when a finger lands instead of jumping there, then tracks the finger closely.
    private func movePointer() {
        guard followsFinger, !mouseDriven, let panel else { return }
        guard let finger = model.finger else { glidingPointer = nil; return }
        let target = panel.pointerPosition(x: finger.x, y: finger.y)
        let here = glidingPointer ?? {
            let now = NSEvent.mouseLocation
            return CGPoint(x: now.x, y: (NSScreen.screens.first?.frame.height ?? 0) - now.y)
        }()
        let distance = hypot(target.x - here.x, target.y - here.y)
        let next = distance < 2 ? target : CGPoint(x: here.x + (target.x - here.x) * 0.3, y: here.y + (target.y - here.y) * 0.3)
        glidingPointer = next
        CGWarpMouseCursorPosition(next)
    }

    private var needsPressNow: Bool { model.needsPress }

    /// The pad was pressed down: in press mode, this is where the word begins.
    private func pressed(session id: Int) {
        guard isActive, id == session, model.needsPress, !strokeCancelled else { return }
        flush()
        guard let finger = model.finger, !model.isInking else { return }
        // Pressing flattens the fingertip and nudges its reading, so the word starts where the finger was a moment before.
        let now = ProcessInfo.processInfo.systemUptime
        let aimed = recent.last { now - $0.time >= 0.10 } ?? recent.first ?? (x: finger.x, y: finger.y, time: now)
        model.setInking(true)
        stroke = [(x: aimed.x, y: aimed.y)]
        model.begin(at: .init(x: aimed.x, y: aimed.y, time: now, strokeStart: true))
        recent = []
    }

    /// Gathers one finger's path from touch-down to lift-off, then decodes it. A second finger cancels the stroke
    /// (it is a scroll or a gesture, not a word).
    private func collect(_ sample: SwipeInbox.Sample) {
        switch sample.fingers {
        case 0:
            let path = stroke
            let cancelled = strokeCancelled
            stroke = []; strokeCancelled = false
            if !cancelled, !path.isEmpty { commit(path) }
        case 1:
            guard !strokeCancelled, model.isInking || !model.needsPress else { return }
            stroke.append((x: min(max(Double(sample.x), 0), 1), y: min(max(1 - Double(sample.y), 0), 1)))
            if stroke.count > 4000 { strokeCancelled = true; stroke = [] }
        default:
            strokeCancelled = true
            stroke = []
            model.setInking(false)
        }
    }

    /// Decodes a finished stroke and types the word. A stroke that barely moves is a tap on a key: a letter, a
    /// punctuation mark, Backspace or Return.
    private func commit(_ path: [(x: Double, y: Double)]) {
        // Anything the person typed themselves since the last word means what was typed here can't be taken back.
        if SwipeGuard.shared.takeUserKey() { lastTyped = 0; lastSpaced = false }
        let measured = SwipeDecoder.measured(path)
        guard SwipeDecoder.pathLength(measured) >= 0.07 else { tap(path); return }
        guard path.count >= 4 else { return }
        let words = SwipeDecoder.shared.decode(path)
        NSLog("swipepad: decoded %@ from %d points", words.joined(separator: ", "), path.count)
        guard var word = words.first else { model.show(candidates: []); return }
        if capitalizeNext { word = word.prefix(1).uppercased() + word.dropFirst() }
        capitalizeNext = false
        model.show(candidates: words)
        guard canType else { return }
        let out = word + (addsSpace ? " " : "")
        SwipeTyper.type(out)
        lastTyped = out.count
        lastSpaced = addsSpace
    }

    private var canType: Bool { !dryRun && !IsSecureEventInputEnabled() }

    private func tap(_ path: [(x: Double, y: Double)]) {
        let x = path.map(\.x).reduce(0, +) / Double(path.count), y = path.map(\.y).reduce(0, +) / Double(path.count)
        let key = SwipeKeyboard.key(atX: x, y: y)
        NSLog("swipepad: tap %@", String(key))
        model.show(candidates: [String(key)])
        guard canType else { return }
        switch key {
        case "⌫":
            SwipeTyper.press(51, times: min(max(lastTyped, 1), 60))
            lastTyped = 0; lastSpaced = false
        case "↵":
            SwipeTyper.press(36)
            lastTyped = 0; lastSpaced = false; capitalizeNext = true
        case ".", ",", "?", "!":
            // Punctuation joins the word before it: take back the space the word added, then add one after.
            if lastSpaced { SwipeTyper.press(51) }
            let out = String(key) + (addsSpace ? " " : "")
            SwipeTyper.type(out)
            lastTyped = out.count; lastSpaced = addsSpace; capitalizeNext = key != ","
        case "'":
            if lastSpaced { SwipeTyper.press(51) }
            SwipeTyper.type("'")
            lastTyped = 1; lastSpaced = false
        default:
            let letter = String(key).lowercased()
            SwipeTyper.type(capitalizeNext ? letter.uppercased() : letter)
            lastTyped = 1; lastSpaced = false; capitalizeNext = false
        }
    }
}

// MARK: - The overlay

/// A glass panel that shows the keyboard without taking focus or the pointer.
@MainActor
private final class SwipePadPanel: NSPanel {
    /// The keyboard is 660 × 340 at full size; the panel is that plus its header, word strip and padding.
    static func size(scale: Double) -> NSSize {
        NSSize(width: 2 * padding + 660 * scale, height: padding + headerHeight + spacing + stripHeight + spacing + 340 * scale + padding)
    }
    // The keyboard fills what is left under the header and the word strip, so its place on screen is known exactly.
    static let padding: CGFloat = 20, spacing: CGFloat = 12, headerHeight: CGFloat = 20, stripHeight: CGFloat = 28

    /// The keyboard's size on screen, in points.
    var keyboardSize: CGSize {
        let top = Self.padding + Self.headerHeight + Self.spacing + Self.stripHeight + Self.spacing
        return CGSize(width: frame.width - 2 * Self.padding, height: frame.height - top - Self.padding)
    }

    /// The inverse of `pointerPosition`: where a pointer position falls on the keyboard (can lie outside 0…1).
    func keyboardPoint(forPointer point: CGPoint) -> CGPoint {
        let top = Self.padding + Self.headerHeight + Self.spacing + Self.stripHeight + Self.spacing
        let size = keyboardSize
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitY = primaryHeight - point.y
        return CGPoint(x: (point.x - frame.minX - Self.padding) / size.width, y: (frame.maxY - top - appKitY) / size.height)
    }

    /// Where a point on the keyboard (0…1 across, 0…1 down) is on screen, in the coordinates the pointer uses.
    func pointerPosition(x: Double, y: Double) -> CGPoint {
        let top = Self.padding + Self.headerHeight + Self.spacing + Self.stripHeight + Self.spacing
        let width = frame.width - 2 * Self.padding, height = frame.height - top - Self.padding
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitX = frame.minX + Self.padding + x * width
        let appKitY = frame.maxY - top - y * height
        return CGPoint(x: appKitX, y: primaryHeight - appKitY)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(model: SwipePadModel) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size(scale: SwipePadService.sizeScale)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        identifier = ScreenGrabber.chromeIdentifier
        setAccessibilityLabel("Swipe Pad")
        let host = NSHostingView(rootView: SwipePadView(model: model))
        host.sizingOptions = []
        contentView = host
    }

    func present() {
        let size = Self.size(scale: SwipePadService.sizeScale)
        setContentSize(size)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen {
            let area = screen.dockClearFrame
            setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: area.minY + 40))
        }
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.16; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.16; self.animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { self.orderOut(nil) } })
    }
}

private struct SwipePadView: View {
    let model: SwipePadModel

    var body: some View {
        TimelineView(.animation) { _ in
            let snapshot = model.snapshot()
            VStack(spacing: 12) {
                header(snapshot)
                candidateStrip(snapshot)
                Canvas { context, size in Self.draw(snapshot, in: &context, size: size) }
                    .accessibilityHidden(true)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FrostedSurface(cornerRadius: 30) }
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("swipepad-overlay")
            .accessibilityLabel("Swipe Pad keyboard")
            .accessibilityValue(Text(verbatim: snapshot.key.map { "Finger on \($0)" } ?? "No finger"))
        }
    }

    private func candidateStrip(_ snapshot: SwipePadModel.Snapshot) -> some View {
        let words = snapshot.candidates
        return HStack(spacing: 14) {
            if let best = words.first {
                Text(best).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                ForEach(Array(words.dropFirst()), id: \.self) { Text($0).font(.system(size: 16, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5)) }
            } else {
                Text(" ").font(.system(size: 22))
            }
        }
        .frame(height: SwipePadPanel.stripHeight)
        .opacity(words.isEmpty ? 0 : max(0, 1 - max(0, snapshot.candidateAge - 2.5) / 1.5))
    }

    private func header(_ snapshot: SwipePadModel.Snapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.draw.fill").font(.system(size: 15, weight: .semibold))
            Text("Swipe Pad").font(.system(size: 14, weight: .semibold))
            Spacer()
            if snapshot.finger == nil {
                let left = max(0, 1 - snapshot.idleFor / SwipeGuard.idleLimit)
                Capsule().fill(.white.opacity(0.16)).frame(width: 54, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(.white.opacity(0.8)).frame(width: 54 * left, height: 4) }
            }
            if snapshot.usingMouse, !snapshot.inking {
                Text("hold the button on the first letter, drag, release").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            } else if snapshot.needsPress, snapshot.finger != nil, !snapshot.inking {
                Text("press firmly on the first letter, then swipe").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
            Text("esc to leave").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .frame(height: SwipePadPanel.headerHeight)
        .foregroundStyle(.white)
    }

    private static func draw(_ snapshot: SwipePadModel.Snapshot, in context: inout GraphicsContext, size: CGSize) {
        let now = ProcessInfo.processInfo.systemUptime
        let scale = size.height / 340
        let gap: CGFloat = 5 * scale
        for key in SwipeKeyboard.drawn {
            let rect = CGRect(x: (key.centerX - key.width / 2) * size.width + gap / 2, y: (key.centerY - key.height / 2) * size.height + gap / 2,
                              width: key.width * size.width - gap, height: key.height * size.height - gap)
            let shape = Path(roundedRect: rect, cornerRadius: 12 * scale, style: .continuous)
            let lit = key.letter == snapshot.key
            context.fill(shape, with: .color(.white.opacity(lit ? 0.9 : 0.09)))
            context.stroke(shape, with: .color(.white.opacity(lit ? 0 : 0.14)), lineWidth: 1)
            let isLetter = key.letter.isLetter
            let letter = Text(String(key.letter)).font(.system(size: (lit ? 26 : 20) * scale * (isLetter ? 1 : 0.9), weight: .medium, design: .rounded))
                .foregroundColor(lit ? .black.opacity(0.85) : .white.opacity(0.78))
            context.draw(letter, at: CGPoint(x: rect.midX, y: rect.midY))
        }
        func place(_ p: SwipePadModel.Point) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        // The trail: each stretch fades with its age, and a lifted finger starts a new stroke.
        for (previous, point) in zip(snapshot.trail, snapshot.trail.dropFirst()) where !point.strokeStart {
            let age = (now - point.time) / SwipePadModel.trailLife
            guard age < 1 else { continue }
            var path = Path()
            path.move(to: place(previous))
            path.addLine(to: place(point))
            let fade = pow(1 - age, 1.4)
            context.stroke(path, with: .color(Color(red: 0.36, green: 0.72, blue: 1).opacity(0.9 * fade)),
                           style: StrokeStyle(lineWidth: (3 + 5 * fade) * scale, lineCap: .round, lineJoin: .round))
        }
        if let finger = snapshot.finger {
            let centre = place(finger)
            context.fill(Path(ellipseIn: CGRect(x: centre.x - 16, y: centre.y - 16, width: 32, height: 32)), with: .color(Color(red: 0.36, green: 0.72, blue: 1).opacity(0.25)))
            if snapshot.drawsPointer {
                context.fill(Path(ellipseIn: CGRect(x: centre.x - 7, y: centre.y - 7, width: 14, height: 14)), with: .color(snapshot.inking ? Color(red: 0.36, green: 0.72, blue: 1) : .white.opacity(0.85)))
            }
            // With the pointer following, it sits at the centre of this ring.
            context.stroke(Path(ellipseIn: CGRect(x: centre.x - 16, y: centre.y - 16, width: 32, height: 32)), with: .color(Color(red: 0.36, green: 0.72, blue: 1).opacity(snapshot.inking ? 0.9 : 0.5)), lineWidth: 2)
        }
    }
}

// MARK: - Settings

struct SwipePadSettings: View {
    @AppStorage(SwipePadService.enabledKey) private var enabled = false
    @AppStorage(SwipePadService.spaceKey) private var spaceAfter = true
    @AppStorage(SwipePadService.startKey) private var start = "press"
    @AppStorage(SwipePadService.reachKey) private var reach = 0.07
    @AppStorage(SwipePadService.followKey) private var pointerFollows = true
    @AppStorage(SwipePadService.sizeKey) private var keyboardSize = 0.75
    @AppStorage(SwipePadService.mouseKey) private var useMouse = true
    @AppStorage(SwipePadService.mouseSpeedKey) private var mouseSpeed = 1.0
    @State private var service = SwipePadService.shared

    var body: some View {
        Form {
            Section {
                Toggle("Swipe to type on the trackpad", isOn: $enabled)
                    .accessibilityIdentifier("swipepad-enabled")
                LabeledContent("Shortcut") { ShortcutRecorder(id: SwipePadService.toggleShortcutID) }
                Picker("Start a word", selection: $start) {
                    Text("Press firmly on the first letter").tag("press")
                    Text("Touch down").tag("touch")
                }
                .accessibilityIdentifier("swipepad-start-mode")
                HStack {
                    Text("Edge reach").frame(width: 130, alignment: .leading)
                    Slider(value: $reach, in: 0...0.15).accessibilityIdentifier("swipepad-reach")
                    Text("\(Int((reach * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Keyboard size").frame(width: 130, alignment: .leading)
                    Slider(value: $keyboardSize, in: 0.5...1).accessibilityIdentifier("swipepad-size")
                    Text("\(Int((keyboardSize * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
                Toggle("Use a mouse as well", isOn: $useMouse).accessibilityIdentifier("swipepad-mouse")
                if useMouse {
                    HStack {
                        Text("Mouse sensitivity").frame(width: 130, alignment: .leading)
                        Slider(value: $mouseSpeed, in: 0.3...3).accessibilityIdentifier("swipepad-mouse-speed")
                        Text(String(format: "%.1f×", mouseSpeed)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Move the pointer with my finger", isOn: $pointerFollows).accessibilityIdentifier("swipepad-follow")
                Toggle("Add a space after each word", isOn: $spaceAfter).accessibilityIdentifier("swipepad-space")
                if enabled {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        LabeledContent("Status") {
                            if service.isActive {
                                Label("Swipe mode is on", systemImage: "hand.draw.fill").foregroundStyle(.blue)
                            } else if let obstacle = service.obstacle() {
                                Label(obstacle, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .multilineTextAlignment(.trailing)
                            } else {
                                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                        .accessibilityIdentifier("swipepad-status")
                    }
                    Button("Start swipe mode") { service.enter() }
                        .accessibilityIdentifier("swipepad-start")
                        .disabled(service.isActive)
                }
                if let notice = service.notice {
                    Label(notice, systemImage: "info.circle").foregroundStyle(.secondary)
                        .accessibilityIdentifier("swipepad-notice")
                }
            } footer: {
                Text("Start swipe mode, then drag one finger across the trackpad over the letters of a word, as on a phone keyboard: the whole trackpad is the keyboard, and the top of the pad is the top row. Start each word with a firm press (a click) on its first letter, then swipe without lifting; or switch to touch-down starts. Lift to type the best match into the app you were in; the likeliest alternatives show above the keys. A tap types that one letter. The bottom row has , . ? ! \u{2019}, Backspace (takes back the last word) and Return: tap one with the same firm press. Punctuation joins the word before it, and the next word after . ? ! or Return starts with a capital. With a mouse (1\u{00D7} is your normal pointer speed; the slider speeds it up or slows it down while swiping), move it over the keys, hold the left button on the first letter, drag through the word and release; a click on a key taps it. Edge reach leaves a margin at the rim of the trackpad out of the keyboard, so the outer keys (Q, P, A, L, Z, M) are reached before your finger runs out of pad; raise it if the sides are still hard to reach. Press the real Delete key to take a word back. While it is on the pointer is held still and clicks and scrolling are ignored. Esc, the shortcut, or five seconds without a touch always leave it, and it lets go by itself if Fluence stops responding, a password field takes the keyboard, or the app quits. This is a preview: the word list is English only.")
            }
        }
        .formStyle(.settingsPage)
        .onChange(of: enabled) { service.settingChanged() }
    }
}

extension SettingsPane {
    @MainActor static let swipePad = SettingsPane(
        id: "swipe-pad", title: "Swipe Pad", symbol: "hand.draw", tint: .teal,
        group: "Mac & Windows", subtitle: "Trace words across the trackpad as if it were a keyboard (preview).",
        content: { AnyView(SwipePadSettings()) }
    )
}

// MARK: - Test run

/// `--swipepad-sim`: enters swipe mode and plays a finger across the keys as if from the trackpad, logging what the
/// overlay saw. `--swipepad-hold` then keeps the finger down, so the mode stays on until Esc is pressed.
@MainActor
final class SwipePadSim {
    static let shared = SwipePadSim()
    static func run() { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { shared.begin() } } }

    private let service = SwipePadService.shared
    private let hold = CommandLine.arguments.contains("--swipepad-hold")
    private var centers: [SwipeKeyboard.Key] = []
    private var step = 0
    private var seen = ""
    private var before = NSPoint.zero
    private var lifted: Date?
    private var timer: Timer?

    private func begin() {
        before = NSEvent.mouseLocation
        service.dryRun = !CommandLine.arguments.contains("--swipepad-type")
        service.enter(ignoringSetting: true)
        NSLog("swipepad-sim: entered=%d notice=%@", service.isActive, service.notice ?? "-")
        guard service.isActive else { return }
        if let index = CommandLine.arguments.firstIndex(of: "--swipepad-mouse-script"), CommandLine.arguments.indices.contains(index + 1) {
            runMouseScript(CommandLine.arguments[index + 1])
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--swipepad-script"), CommandLine.arguments.indices.contains(index + 1) {
            runScript(CommandLine.arguments[index + 1])
            return
        }
        centers = "SWIPE".compactMap { letter in SwipeKeyboard.keys.first { $0.letter == letter } }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { SwipePadSim.shared.tick() }
        }
    }

    private func tick() {
        let total = 40 * (centers.count - 1)
        if !service.isActive {
            timer?.invalidate()
            NSLog("swipepad-sim: ended active=0 after %@ notice=%@", lifted.map { String(format: "%.1fs idle", Date().timeIntervalSince($0)) } ?? "stroke", service.notice ?? "none (Esc or shortcut)")
            return
        }
        if step <= total {
            let segment = min(step / 40, centers.count - 2)
            let t = Double(step - segment * 40) / 40
            let a = centers[segment], b = centers[segment + 1]
            let margin = SwipePadService.reach
            func raw(_ v: Double) -> Float { Float(margin + v * (1 - 2 * margin)) }
            SwipePadService.receive(fingers: 1, x: raw(a.centerX + (b.centerX - a.centerX) * t), y: raw(1 - (a.centerY + (b.centerY - a.centerY) * t)))
            if step == 1 { SwipeGuard.shared.onPress?() }   // the firm press that starts a word
            if step % 40 == 20 { DispatchQueue.main.async { MainActor.assumeIsolated { SwipePadSim.shared.sample() } } }
            step += 1
        } else if hold {
            SwipePadService.receive(fingers: 1, x: 0.5, y: 0.5)
        } else if lifted == nil {
            NSLog("swipepad-sim: keys under finger at midpoints=%@ pointerMoved=%d", seen, NSEvent.mouseLocation != before)
            SwipePadService.receive(fingers: 0, x: 0, y: 0)
            lifted = Date()
        }
    }

    // MARK: Script: `--swipepad-script "hello world|.|<"` swipes each word, and taps a one-character item. "<" is Backspace, ">" Return.
    private var frames: [(fingers: Int, x: Double, y: Double, press: Bool)] = []
    private var frameIndex = 0

    private func runScript(_ script: String) {
        let margin = SwipePadService.reach
        func raw(_ v: Double) -> Double { margin + v * (1 - 2 * margin) }
        func centre(_ letter: Character) -> (x: Double, y: Double)? {
            let mapped: Character = letter == "<" ? "⌫" : letter == ">" ? "↵" : letter
            let key = SwipeKeyboard.drawn.first { $0.letter == mapped || $0.letter.lowercased() == String(mapped) }
            return key.map { (x: $0.centerX, y: $0.centerY) }
        }
        for item in script.split(separator: "|").map(String.init) {
            var points: [(x: Double, y: Double)] = []
            if item.count == 1, let one = item.first, let c = centre(one) {
                points = Array(repeating: c, count: 6)
            } else {
                let centres = item.compactMap { centre($0) }
                for (a, b) in zip(centres, centres.dropFirst()) { for step in 0..<14 { let t = Double(step) / 14; points.append((a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)) } }
                if let last = centres.last { points.append(last) }
            }
            for (index, point) in points.enumerated() { frames.append((1, raw(point.x), raw(1 - point.y), index == 0)) }
            frames.append((0, 0, 0, false)); frames.append((0, 0, 0, false))
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { SwipePadSim.shared.scriptTick() }
        }
    }

    private func scriptTick() {
        guard service.isActive else { timer?.invalidate(); NSLog("swipepad-sim: script stopped early"); return }
        if frameIndex < frames.count {
            let frame = frames[frameIndex]
            SwipePadService.receive(fingers: frame.fingers, x: Float(frame.x), y: Float(frame.y))
            if frame.press { SwipeGuard.shared.onPress?() }
            frameIndex += 1
        } else {
            timer?.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { NSLog("swipepad-sim: script done"); self.service.finish(.user) } }
        }
    }

    // MARK: Mouse script: the same items as the script above, played as real mouse events (movement, button down, drag, up).
    private enum Step { case go(x: Double, y: Double, held: Bool), down, up }
    private var steps: [Step] = []
    private var stepIndex = 0
    private var buttonHeld = false

    private func runMouseScript(_ script: String) {
        func centre(_ letter: Character) -> (x: Double, y: Double)? {
            let mapped: Character = letter == "<" ? "⌫" : letter == ">" ? "↵" : letter
            return SwipeKeyboard.drawn.first { $0.letter == mapped || $0.letter.lowercased() == String(mapped) }.map { (x: $0.centerX, y: $0.centerY) }
        }
        for item in script.split(separator: "|").map(String.init) {
            let centres = (item.count == 1 ? [item.first!] : Array(item)).compactMap { centre($0) }
            guard let first = centres.first else { continue }
            steps.append(.go(x: first.x, y: first.y, held: false))
            steps.append(.down)
            for point in centres.dropFirst() { steps.append(.go(x: point.x, y: point.y, held: true)) }
            steps.append(.up)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 90, repeats: true) { _ in
            MainActor.assumeIsolated { SwipePadSim.shared.mouseTick() }
        }
    }

    private func post(_ type: CGEventType, at point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.post(tap: .cghidEventTap)
    }

    private var simPointer = CGPoint(x: 0, y: 0)

    private func mouseTick() {
        guard service.isActive else { timer?.invalidate(); NSLog("swipepad-sim: mouse script stopped early"); return }
        guard stepIndex < steps.count else {
            timer?.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { NSLog("swipepad-sim: mouse script done"); self.service.finish(.user) } }
            return
        }
        switch steps[stepIndex] {
        case .down:
            post(.leftMouseDown, at: simPointer); stepIndex += 1
        case .up:
            post(.leftMouseUp, at: simPointer); stepIndex += 1
        case .go(let x, let y, let held):
            guard let target = service.screenPoint(x: x, y: y) else { return }
            if simPointer == .zero { simPointer = CGPoint(x: target.x - 40, y: target.y) }
            if let actual = service.mouseScreenPoint { simPointer = actual }
            let dx = target.x - simPointer.x, dy = target.y - simPointer.y
            let distance = hypot(dx, dy)
            if distance < 2.5 { stepIndex += 1; return }
            // Aim for the target allowing for the sensitivity setting, which multiplies each movement.
            let gain = UserDefaults.standard.object(forKey: SwipePadService.mouseSpeedKey) as? Double ?? 1
            let step = min(distance, 9 * gain) / distance / gain
            simPointer = CGPoint(x: simPointer.x + dx * step, y: simPointer.y + dy * step)
            post(held ? .leftMouseDragged : .mouseMoved, at: simPointer)
        }
    }

    private func sample() { if let key = service.model.snapshot().key { seen.append(key) } }
}
