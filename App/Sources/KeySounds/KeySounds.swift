import AppKit
import ApplicationServices
import AVFoundation
import Observation
import os

/// Plays a mechanical keyboard sound for every key you press, in any app (the idea behind Klack).
///
/// Nothing runs while it is off: no event tap and no audio engine. Turning it on adds one client to the shared input
/// router (the Accessibility access the other key features use), loads the chosen profile, and starts a small audio
/// engine. A key press is only a lookup and a voice slot filled on the router's own thread, so the main thread is never
/// involved and typing is never held up.
///
/// The recordings are Mechvibes' switch packs (MIT), repacked small; see `App/Resources/KeySounds/ATTRIBUTION.md`.
@MainActor
@Observable
final class KeySounds {
    static let shared = KeySounds()

    static let enabledKey = "keySoundsEnabled"
    static let profileKey = "keySoundsProfile"
    static let volumeKey = "keySoundsVolume"
    static let releaseKey = "keySoundsRelease"
    static let varietyKey = "keySoundsVariety"
    private static let clientID = "key-sounds"

    struct Profile: Identifiable, Hashable {
        let id: String
        let name: String
        let blurb: String
    }

    /// In the order they are offered.
    static let profiles: [Profile] = [
        Profile(id: "blue", name: "Cherry MX Blue", blurb: "Clicky and crisp"),
        Profile(id: "brown", name: "Cherry MX Brown", blurb: "Tactile and soft"),
        Profile(id: "red", name: "Cherry MX Red", blurb: "Linear and quiet"),
        Profile(id: "black", name: "Cherry MX Black", blurb: "Linear and heavy"),
        Profile(id: "topre", name: "Topre Purple", blurb: "Deep and thocky"),
        Profile(id: "oreo", name: "EG Oreo", blurb: "Creamy and thocky"),
    ]
    static let defaultProfile = "brown"

    // Settings, stored here so views update (and written to defaults).
    var enabled: Bool { didSet { defaults.set(enabled, forKey: Self.enabledKey); sync() } }
    var profile: String {
        didSet {
            defaults.set(profile, forKey: Self.profileKey)
            if running { loadProfile(preview: true) }
        }
    }
    /// 0...1
    var volume: Double { didSet { defaults.set(volume, forKey: Self.volumeKey); engine.setVolume(Float(volume)) } }
    /// Whether letting go of a key makes a (softer) sound too.
    var release: Bool { didSet { defaults.set(release, forKey: Self.releaseKey); pushOptions() } }
    /// Slight random pitch and loudness per press, and each key placed left to right by where it sits.
    var variety: Bool { didSet { defaults.set(variety, forKey: Self.varietyKey); pushOptions() } }

    /// On, but the Accessibility access it needs is missing. The menu says so and offers the way to grant it.
    private(set) var needsPermission = false
    /// On, allowed, but the sound bank could not be loaded.
    private(set) var failed = false
    private(set) var running = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let engine = KeySoundEngine()
    @ObservationIgnored private var retry: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        let saved = d.string(forKey: Self.profileKey) ?? Self.defaultProfile
        profile = Self.profiles.contains { $0.id == saved } ? saved : Self.defaultProfile
        volume = d.object(forKey: Self.volumeKey) != nil ? min(max(d.double(forKey: Self.volumeKey), 0), 1) : 0.6
        release = d.object(forKey: Self.releaseKey) as? Bool ?? true
        variety = d.object(forKey: Self.varietyKey) as? Bool ?? true
    }

    // MARK: Lifecycle

    /// Makes what is running match the switch. Safe to call any number of times.
    func sync() {
        if enabled { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        guard AXIsProcessTrusted() else {
            needsPermission = true
            // Ask once per switch-on; the retry below picks it up as soon as it is granted.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            scheduleRetry()
            return
        }
        needsPermission = false
        retry?.invalidate(); retry = nil
        engine.setVolume(Float(volume))
        pushOptions()
        guard loadProfile(preview: false) else { failed = true; return }
        failed = false
        let engine = self.engine
        let client = InputRouter.Client(
            id: Self.clientID, priority: 90,
            wants: { type, _ in type == .keyDown || type == .keyUp || type == .flagsChanged },
            handle: { _, _ in true },
            inline: { type, event in
                KeySoundEngine.noteEvent(type: type, event: event, engine: engine)
                return true
            },
            tapWasDisabled: {})
        guard InputRouter.shared.register(client) else {
            needsPermission = true
            engine.stop()
            scheduleRetry()
            return
        }
        running = true
        engine.start()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KeySounds.shared.engine.start() }
        }
    }

    private func stop() {
        retry?.invalidate(); retry = nil
        needsPermission = false
        failed = false
        guard running else { return }
        InputRouter.shared.unregister(Self.clientID)
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        engine.stop()
        engine.unload()
        running = false
    }

    /// While the access is missing, looks again every couple of seconds (the person is in System Settings).
    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled, !self.running else { return }
                if AXIsProcessTrusted() { self.retry?.invalidate(); self.retry = nil; self.start() }
            }
        }
    }

    /// Asks macOS for the Accessibility access again (the system dialog, or a way into Settings).
    func requestPermission() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    private func loadProfile(preview: Bool) -> Bool {
        let ok = engine.load(profile: profile)
        if ok, preview { engine.preview() }
        return ok
    }

    private func pushOptions() { engine.setOptions(release: release, variety: variety) }

    /// Plays one sample press, so a changed profile or volume can be heard right away.
    func preview() { if running { engine.preview() } }

    // MARK: Testing

    /// `--keysounds-selftest <file>`: checks every profile loads and has sound for every key, then drives the engine.
    func selfTest(report: String) {
        var lines: [String] = []
        for p in Self.profiles {
            let engine = KeySoundEngine()
            guard engine.load(profile: p.id) else { lines.append("\(p.id): LOAD FAILED"); continue }
            lines.append("\(p.id): \(engine.diagnostics())")
        }
        let engine = KeySoundEngine()
        if engine.load(profile: Self.defaultProfile) {
            engine.setVolume(0.0)
            engine.start()
            for code in [0, 1, 49, 36, 55, 56, 51, 120, 200] {
                engine.trigger(keyCode: code, down: true)
                engine.trigger(keyCode: code, down: false)
            }
            lines.append("engine running: \(engine.isRunning) voices after burst: \(engine.activeVoices) triggers: \(engine.triggerCount)")
            Thread.sleep(forTimeInterval: 0.6)
            lines.append("voices after 0.6s: \(engine.activeVoices) rendered frames: \(engine.renderedFrames)")
            engine.stop(); engine.unload()
        }
        // Live path (only when switched on through the arguments): synthetic F19 presses through the real event tap.
        lines.append("live: enabled \(enabled) running \(running) needsPermission \(needsPermission) trusted \(AXIsProcessTrusted())")
        if running {
            let before = self.engine.triggerCount
            for down in [true, false, true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: 80, keyDown: down)?.post(tap: .cgSessionEventTap)
            }
            Thread.sleep(forTimeInterval: 0.5)
            lines.append("live triggers from 4 synthetic F19 events (2 presses, 2 releases): \(self.engine.triggerCount - before) engine running: \(self.engine.isRunning)")
        }
        try? lines.joined(separator: "\n").appending("\n").write(toFile: report, atomically: true, encoding: .utf8)
    }
}

// MARK: - The sound engine

/// Mixes key sounds itself in an audio render callback instead of using a player node per sound: a press only
/// claims a voice slot (no allocation, no Objective-C calls), so it is safe to trigger from the router thread, and the
/// latency is one audio buffer. Pitch and stereo position are per voice.
final class KeySoundEngine: @unchecked Sendable {
    /// One sound being played.
    private struct Voice {
        var active = false
        var start = 0       // first frame of the sample in the bank
        var length = 0      // frames in the sample
        var position = 0.0  // frames played so far (fractional, for pitch)
        var rate = 1.0
        var left: Float = 0
        var right: Float = 0
    }

    private static let maxVoices = 32
    private static let sampleRate = 44_100.0

    private let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        p.initialize(to: os_unfair_lock())
        return p
    }()
    private let voices: UnsafeMutablePointer<Voice> = {
        let p = UnsafeMutablePointer<Voice>.allocate(capacity: maxVoices)
        p.initialize(repeating: Voice(), count: maxVoices)
        return p
    }()

    // Guarded by `lock` (the render callback takes it too).
    private var samples: UnsafeMutablePointer<Float>?
    private var sampleCount = 0
    /// Per macOS key code: where its press and its release sit in `samples` ([start, length] each); length 0 = none.
    private var table = [[Int]](repeating: [0, 0, 0, 0], count: 128)
    private var releaseSounds = true
    private var variety = true
    private var fallbackCode = 38

    private var avEngine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var configObserver: NSObjectProtocol?
    private var volume: Float = 0.6

    private let counters = OSAllocatedUnfairLock(initialState: (triggers: 0, frames: 0))
    var triggerCount: Int { counters.withLock { $0.triggers } }
    var renderedFrames: Int { counters.withLock { $0.frames } }
    var isRunning: Bool { avEngine?.isRunning == true }
    var activeVoices: Int {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return (0..<Self.maxVoices).filter { voices[$0].active }.count
    }

    deinit {
        unload()
        voices.deallocate()
        lock.deallocate()
    }

    // MARK: Loading

    /// Reads a profile from the app's resources into memory (about 3.5 MB). Returns false if it can't.
    func load(profile id: String) -> Bool {
        guard let folder = Bundle.main.url(forResource: "KeySounds", withExtension: nil),
              let audio = try? AVAudioFile(forReading: folder.appendingPathComponent(id + ".m4a")),
              let data = try? Data(contentsOf: folder.appendingPathComponent(id + ".json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let keys = json["keys"] as? [String: [Double]] else { return false }
        let frames = AVAudioFrameCount(audio.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frames),
              (try? audio.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else { return false }
        let count = Int(buffer.frameLength)
        let bank = UnsafeMutablePointer<Float>.allocate(capacity: count)
        bank.update(from: channel, count: count)

        // Where each key's sounds start, by macOS key code.
        var map = [[Int]](repeating: [0, 0, 0, 0], count: 128)
        let sourceRate = audio.processingFormat.sampleRate
        for (code, name) in Self.keyNames {
            guard let t = keys[name], t.count == 4 else { continue }
            var entry = [Int](repeating: 0, count: 4)
            for part in 0..<2 {
                let start = Int((t[part * 2] * sourceRate).rounded())
                let length = Int((t[part * 2 + 1] * sourceRate).rounded())
                guard start >= 0, length > 0, start + length <= count else { continue }
                entry[part * 2] = start
                entry[part * 2 + 1] = length
            }
            map[code] = entry
        }
        os_unfair_lock_lock(lock)
        let old = samples
        for i in 0..<Self.maxVoices { voices[i].active = false }
        samples = bank
        sampleCount = count
        table = map
        os_unfair_lock_unlock(lock)
        old?.deallocate()
        return true
    }

    /// Frees the sound bank (the engine must be stopped or the voices are silent).
    func unload() {
        os_unfair_lock_lock(lock)
        let old = samples
        for i in 0..<Self.maxVoices { voices[i].active = false }
        samples = nil
        sampleCount = 0
        os_unfair_lock_unlock(lock)
        old?.deallocate()
    }

    func diagnostics() -> String {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        var withDown = 0, withUp = 0, silent = 0
        var peak: Float = 0
        for (code, _) in Self.keyNames {
            let t = table[code]
            if t[1] > 0 { withDown += 1 } else { continue }
            if t[3] > 0 { withUp += 1 }
            var p: Float = 0
            if let samples { for i in t[0]..<(t[0] + t[1]) { p = max(p, abs(samples[i])) } }
            if p < 0.02 { silent += 1 }
            peak = max(peak, p)
        }
        return "frames \(sampleCount) keys with press \(withDown) release \(withUp) near-silent \(silent) peak \(peak)"
    }

    // MARK: Engine

    func start() {
        if avEngine == nil {
            let engine = AVAudioEngine()
            let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2)!
            let node = AVAudioSourceNode(format: format) { [unowned self] silence, _, frameCount, list in
                self.render(silence: silence, frameCount: Int(frameCount), list: list)
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, fromBus: 0, toBus: 0, format: format)
            engine.mainMixerNode.outputVolume = volume * volume * 1.8
            avEngine = engine
            source = node
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                self?.restartIfNeeded()
            }
        }
        restartIfNeeded()
    }

    private func restartIfNeeded() {
        guard let avEngine, !avEngine.isRunning else { return }
        avEngine.prepare()
        try? avEngine.start()
    }

    func stop() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        avEngine?.stop()
        if let source { avEngine?.detach(source) }
        source = nil
        avEngine = nil
        os_unfair_lock_lock(lock)
        for i in 0..<Self.maxVoices { voices[i].active = false }
        os_unfair_lock_unlock(lock)
    }

    func setVolume(_ value: Float) {
        volume = value
        // Squared, so the slider feels even: the middle is a comfortable level, not already loud.
        avEngine?.mainMixerNode.outputVolume = value * value * 1.8
    }

    func setOptions(release: Bool, variety: Bool) {
        os_unfair_lock_lock(lock)
        releaseSounds = release
        self.variety = variety
        os_unfair_lock_unlock(lock)
    }

    /// A short run of presses, so a changed profile or volume can be judged by ear.
    func preview() {
        trigger(keyCode: 38, down: true)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.09) { [weak self] in self?.trigger(keyCode: 38, down: false) }
    }

    // MARK: Triggering (any thread)

    /// Router thread: turns one key event into a sound.
    static func noteEvent(type: CGEventType, event: CGEvent, engine: KeySoundEngine) {
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown:
            // A held key repeats; one click per press is what a switch does.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            engine.trigger(keyCode: code, down: true)
        case .keyUp:
            engine.trigger(keyCode: code, down: false)
        case .flagsChanged:
            // Modifiers arrive as a change of flags; the key's own flag says whether it went down or up.
            guard let mask = Self.modifierMask[code] else { return }
            let down = event.flags.contains(mask)
            if code == 57 {   // Caps Lock only reports a toggle: always the press
                engine.trigger(keyCode: code, down: true)
            } else {
                engine.trigger(keyCode: code, down: down)
            }
        default: break
        }
    }

    func trigger(keyCode: Int, down: Bool) {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard samples != nil else { return }
        if !down && !releaseSounds { return }
        var entry = table[keyCode >= 0 && keyCode < 128 ? keyCode : 0]
        if entry[1] == 0 { entry = table[fallbackCode] }   // an unlisted key sounds like an ordinary one
        let offset = down ? 0 : 2
        let length = entry[offset + 1]
        guard length > 0 else { return }

        // The quietest voice slot is free, or the one furthest along is stolen.
        var slot = 0
        var best = -1.0
        for i in 0..<Self.maxVoices {
            if !voices[i].active { slot = i; best = .infinity; break }
            let progress = voices[i].position / Double(voices[i].length)
            if progress > best { best = progress; slot = i }
        }

        var rate = 1.0
        var gain: Float = down ? 1.0 : 0.6
        var pan: Float = 0
        if variety {
            rate = Double.random(in: 0.965...1.035)
            gain *= Float.random(in: 0.88...1.0)
            pan = Self.pan[keyCode >= 0 && keyCode < 128 ? keyCode : 0]
        }
        // Equal-power placement between the speakers.
        let angle = (pan + 1) * .pi / 4
        voices[slot] = Voice(active: true, start: entry[offset], length: length, position: 0, rate: rate,
                             left: gain * Float(cos(angle)) * 1.4142, right: gain * Float(sin(angle)) * 1.4142)
        counters.withLock { $0.triggers += 1 }
    }

    // MARK: Rendering (audio thread)

    private func render(silence: UnsafeMutablePointer<ObjCBool>, frameCount: Int,
                        list: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count >= 2,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        var any = false
        os_unfair_lock_lock(lock)
        if let samples {
            for v in 0..<Self.maxVoices where voices[v].active {
                any = true
                var voice = voices[v]
                let last = voice.length - 1
                for frame in 0..<frameCount {
                    let i = Int(voice.position)
                    if i >= last { voice.active = false; break }
                    let fraction = Float(voice.position - Double(i))
                    let a = samples[voice.start + i]
                    let s = a + (samples[voice.start + i + 1] - a) * fraction
                    left[frame] += s * voice.left
                    right[frame] += s * voice.right
                    voice.position += voice.rate
                }
                voices[v] = voice
            }
        }
        os_unfair_lock_unlock(lock)
        silence.pointee = ObjCBool(!any)
        counters.withLock { $0.frames += frameCount }
        return noErr
    }

    // MARK: Key tables

    /// The flag each modifier key sets while it is down, by macOS key code.
    private static let modifierMask: [Int: CGEventFlags] = [
        54: .maskCommand, 55: .maskCommand, 56: .maskShift, 60: .maskShift, 58: .maskAlternate, 61: .maskAlternate,
        59: .maskControl, 62: .maskControl, 57: .maskAlphaShift, 63: .maskSecondaryFn,
    ]

    /// macOS virtual key code → the key's name in the sound index (the Mechvibes names).
    static let keyNames: [Int: String] = [
        0: "KeyA", 1: "KeyS", 2: "KeyD", 3: "KeyF", 4: "KeyH", 5: "KeyG", 6: "KeyZ", 7: "KeyX", 8: "KeyC", 9: "KeyV",
        10: "Backquote", 11: "KeyB", 12: "KeyQ", 13: "KeyW", 14: "KeyE", 15: "KeyR", 16: "KeyY", 17: "KeyT",
        18: "Digit1", 19: "Digit2", 20: "Digit3", 21: "Digit4", 22: "Digit6", 23: "Digit5", 24: "Equal", 25: "Digit9",
        26: "Digit7", 27: "Minus", 28: "Digit8", 29: "Digit0", 30: "BracketRight", 31: "KeyO", 32: "KeyU",
        33: "BracketLeft", 34: "KeyI", 35: "KeyP", 36: "Enter", 37: "KeyL", 38: "KeyJ", 39: "Quote", 40: "KeyK",
        41: "Semicolon", 42: "Backslash", 43: "Comma", 44: "Slash", 45: "KeyN", 46: "KeyM", 47: "Period", 48: "Tab",
        49: "Space", 50: "Backquote", 51: "Backspace", 53: "Escape", 54: "MetaRight", 55: "MetaLeft",
        56: "ShiftLeft", 57: "CapsLock", 58: "AltLeft", 59: "ControlLeft", 60: "ShiftRight", 61: "AltRight",
        62: "ControlRight", 63: "ContextMenu", 65: "NumpadDecimal", 67: "NumpadMultiply", 69: "NumpadAdd",
        71: "NumLock", 75: "NumpadDivide", 76: "NumpadEnter", 78: "NumpadSubtract", 81: "Equal",
        82: "Numpad0", 83: "Numpad1", 84: "Numpad2", 85: "Numpad3", 86: "Numpad4", 87: "Numpad5", 88: "Numpad6",
        89: "Numpad7", 91: "Numpad8", 92: "Numpad9", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 105: "PrintScreen", 107: "ScrollLock", 109: "F10", 111: "F12", 113: "Pause", 114: "Insert",
        115: "Home", 116: "PageUp", 117: "Delete", 118: "F4", 119: "End", 120: "F2", 121: "PageDown", 122: "F1",
        123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp",
    ]

    /// Left-to-right position of each key (in key widths from the left edge), turned into -1...1 stereo placement.
    private static let pan: [Float] = {
        let columns: [Int: Double] = [
            // number row
            50: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 10, 27: 11, 24: 12, 51: 13.6,
            // top letter row
            48: 0.4, 12: 1.5, 13: 2.5, 14: 3.5, 15: 4.5, 17: 5.5, 16: 6.5, 32: 7.5, 34: 8.5, 31: 9.5, 35: 10.5, 33: 11.5,
            30: 12.5, 42: 13.6,
            // home row
            57: 0.5, 0: 1.8, 1: 2.8, 2: 3.8, 3: 4.8, 5: 5.8, 4: 6.8, 38: 7.8, 40: 8.8, 37: 9.8, 41: 10.8, 39: 11.8, 36: 13.2,
            // bottom letter row
            56: 0.8, 6: 2.3, 7: 3.3, 8: 4.3, 9: 5.3, 11: 6.3, 45: 7.3, 46: 8.3, 43: 9.3, 47: 10.3, 44: 11.3, 60: 13,
            // space bar row
            63: 0.4, 59: 1.2, 58: 2.5, 55: 3.8, 49: 6.7, 54: 9.6, 61: 10.9, 62: 12.2,
            // arrows and function keys
            123: 13.4, 125: 14.4, 126: 14.4, 124: 15.4,
            53: 0, 122: 1.8, 120: 2.8, 99: 3.8, 118: 4.8, 96: 6.3, 97: 7.3, 98: 8.3, 100: 9.3, 101: 10.8, 109: 11.8,
            103: 12.8, 111: 13.8,
        ]
        var table = [Float](repeating: 0, count: 128)
        for (code, x) in columns {
            // A key's width spans 0 to 14.6; the middle is 7.3. Kept to ±0.7 so nothing is hard in one ear.
            table[code] = Float(max(-0.7, min(0.7, (x - 7.3) / 7.3 * 0.7)))
        }
        return table
    }()
}
