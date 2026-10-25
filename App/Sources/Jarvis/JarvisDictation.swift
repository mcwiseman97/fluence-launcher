import AVFoundation
import AppKit
import CoreAudio
import IOKit
import Speech

/// Dictation inside Jarvis: the Mac's microphone (or a nearby iPhone that macOS offers as one) into Apple's
/// on-device speech recognizer. Nothing is recorded to disk and the audio never leaves this Mac.
@MainActor
final class JarvisDictation {
    static let shared = JarvisDictation()
    static let engineKey = "jarvisDictationEngine"     // "builtin" (default) or "superwhisper"
    static let micKey = "jarvisMicUID"                 // empty means automatic
    /// A pause this long after you have spoken ends the dictation.
    private let silence: Duration = .milliseconds(1100)

    private var capture: AVCaptureSession?
    private var micTap: MicTap?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTask: Task<Void, Never>?
    private var sendWhenDone = false
    private var heardSpeech = false
    private var starting = false
    /// Which dictation a late callback belongs to, so a finished one can't end the next.
    private var session = 0
    /// When the mic opened by itself to hear your answer to a question.
    private var autoOpenedAt = Date.distantPast
    private(set) var usedMicName = ""
    private var usedMicUID = ""
    /// Microphones that gave no audio this time, so the next try uses a different one.
    private var skippedUIDs = Set<String>()
    private(set) var isListening = false
    /// When set, what is heard goes here instead of into Jarvis's own draft, and nothing is submitted to Jarvis.
    /// Used by the notch's screen page, which sends the words with the picture itself.
    var sink: Sink?

    struct Sink {
        /// The words heard so far (replaces the previous call's text).
        var partial: (String) -> Void
        /// Dictation ended; `heard` is the final text, possibly empty.
        var finished: (_ heard: String) -> Void
        /// Something the person needs to know (a missing permission, no sound).
        var problem: (String) -> Void
    }

    private var sinkText = ""

    private func report(_ text: String) {
        if let sink { sink.problem(text) } else { JarvisAgent.shared.note(text) }
    }

    static var usesBuiltIn: Bool { (UserDefaults.standard.string(forKey: engineKey) ?? "builtin") != "superwhisper" }

    /// `automatic` is the mic opening by itself after a question. A press of the shortcut right after that is
    /// almost certainly someone saying "yes, I'm answering", so it doesn't close the mic they were about to use.
    func toggle(send: Bool, automatic: Bool = false) {
        if isListening {
            if !automatic, Date().timeIntervalSince(autoOpenedAt) < 4 { return }
            stop(submit: true)
        } else {
            if automatic { autoOpenedAt = Date() }
            Task { await start(send: send) }
        }
    }

    private func start(send: Bool) async {
        let agent = JarvisAgent.shared
        if agent.state == .speaking { agent.stop() }
        guard !isListening, !starting, !agent.isBusy else { return }
        starting = true
        defer { starting = false }
        sendWhenDone = send

        guard await Self.speechAllowed() else {
            report("Allow Speech Recognition for Fluence in System Settings > Privacy & Security.")
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            report("Allow the Microphone for Fluence in System Settings > Privacy & Security.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            report("Speech recognition isn't available right now.")
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            report("This language isn't set up for on-device dictation. Add it in System Settings > Keyboard > Dictation.")
            return
        }
        session += 1
        let mine = session
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        // Names of your apps help the recognizer get words like "Dia" right.
        request.contextualStrings = Array(JarvisTools.appNames().prefix(250))
        self.request = request

        // Opening a microphone can block for a while (a phone microphone waking up), so it is done off the main
        // thread: a stalled main thread would also stall the keyboard handling for the Hyper key.
        let wantedUID = UserDefaults.standard.string(forKey: Self.micKey) ?? ""
        let box = RequestBox(request: request)
        skippedUIDs = []
        let skipped = skippedUIDs
        let result = await Task.detached(priority: .userInitiated) { Self.buildCapture(request: box.request, preferredUID: wantedUID, skipping: skipped) }.value
        guard let started = result.session else {
            self.request = nil
            report(result.problem ?? "I couldn't start the microphone.")
            return
        }
        capture = started
        micTap = result.tap
        usedMicName = result.name
        usedMicUID = result.uid

        isListening = true
        heardSpeech = false
        agent.setListening(true)
        sinkText = ""
        if sink == nil { agent.draft = "" }
        armSilence()
        watchForAudio(mine)
        task = Self.makeTask(recognizer: recognizer, request: request) { [weak self] text, final, failed in
            Task { @MainActor in
                guard let self, self.isListening, self.session == mine else { return }
                if let text, !text.isEmpty {
                    if let sink = self.sink { self.sinkText = text; sink.partial(text) } else { JarvisAgent.shared.draft = text }
                    self.heardSpeech = true
                    self.armSilence()
                }
                if final || failed { self.stop(submit: true) }
            }
        }
    }

    // The speech callbacks arrive on other threads, so the task is built outside the main actor.
    nonisolated private static func makeTask(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
                                             handler: @escaping @Sendable (String?, Bool, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }

    /// Ends the dictation a moment after the words stop.
    private func armSilence() {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            guard let self else { return }
            // Before you start talking it waits a good while; once you have, a short pause ends it.
            try? await Task.sleep(for: self.heardSpeech ? self.silence : .seconds(8))
            guard !Task.isCancelled else { return }
            if !self.heardSpeech, self.isListening {
                self.report("I didn't hear anything from “\(self.usedMicName)”. Check the input level in System Settings > Sound > Input, or pick another microphone in Jarvis settings.")
            }
            self.stop(submit: true)
        }
    }

    func stop(submit: Bool) {
        guard isListening else { return }
        isListening = false
        session += 1                     // anything still arriving from this dictation is now ignored
        silenceTask?.cancel()
        silenceTask = nil
        capture?.stopRunning()
        capture = nil
        micTap = nil
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        let agent = JarvisAgent.shared
        agent.setListening(false)
        if let sink {
            // The words belong to whoever asked for them; Jarvis's own draft and request are left alone.
            self.sink = nil
            sink.finished(submit ? sinkText : "")
            return
        }
        let send = sendWhenDone || UserDefaults.standard.bool(forKey: JarvisAgent.autoSendKey)
        if submit, send, !agent.draft.trimmingCharacters(in: .whitespaces).isEmpty { agent.submit(viaVoice: true) }
    }

    // MARK: Permission

    nonisolated private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        default: return false
        }
    }

    // MARK: Choosing the microphone

    private struct RequestBox: @unchecked Sendable { let request: SFSpeechAudioBufferRecognitionRequest }
    private struct Started: @unchecked Sendable { var session: AVCaptureSession?; var tap: MicTap?; var problem: String?; var name: String; var uid = "" }
    private struct Input { let id: AudioDeviceID; let name: String; let uid: String; let kind: Int }

    /// Ranks inputs: an external microphone first, then this Mac's own, then a phone, then anything virtual.
    nonisolated private static func inputs() -> [Input] {
        AudioEndpoint.discover().filter { $0.inputs > 0 }.map { endpoint in
            var transport: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(endpoint.id, &address, 0, nil, &size, &transport)
            let isPhone = endpoint.name.localizedCaseInsensitiveContains("iphone") || endpoint.name.localizedCaseInsensitiveContains("ipad")
            let kind: Int
            switch transport {
            case kAudioDeviceTransportTypeBuiltIn: kind = 1
            case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: kind = 3
            default: kind = isPhone ? 2 : 0
            }
            return Input(id: endpoint.id, name: endpoint.name, uid: endpoint.uid, kind: kind)
        }
    }

    nonisolated private static func currentDefaultInput() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    /// Names of the available microphones, for the settings picker.
    static func availableMicrophones() -> [(uid: String, name: String)] { inputs().map { ($0.uid, $0.name) } }

    /// Reads from the chosen microphone with a capture session, which (unlike the audio engine) works with any input
    /// device regardless of which speakers are in use, and leaves the system's input alone.
    nonisolated private static func buildCapture(request: SFSpeechAudioBufferRecognitionRequest, preferredUID: String, skipping: Set<String>) -> Started {
        // The Mac's own microphone can't hear anything with the lid closed.
        let lidClosed = clamshellClosed()
        let all = inputs().filter { $0.kind != 3 && !skipping.contains($0.uid) && !(lidClosed && $0.kind == 1) }
        guard !all.isEmpty else {
            return Started(session: nil, tap: nil, problem: "No microphone is available. Plug one in, or bring your iPhone near and unlock it so macOS offers it as one, then try again.", name: "")
        }
        // Your choice in settings, else whatever macOS has as the input (Sound settings), else the best-ranked one.
        let systemInput = currentDefaultInput()
        let chosen = all.first { !preferredUID.isEmpty && $0.uid == preferredUID }
        let system = all.first { $0.id == systemInput }
        let wanted = chosen ?? system ?? all.sorted { $0.kind < $1.kind }[0]
        let byID = AVCaptureDevice(uniqueID: wanted.uid)
        let device = byID ?? (wanted.id == systemInput ? AVCaptureDevice.default(for: .audio) : nil)
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else {
            return Started(session: nil, tap: nil, problem: "I couldn't open the microphone “\(wanted.name)”. Pick another under Jarvis settings > Microphone.", name: wanted.name)
        }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        let tap = MicTap(request: request)
        output.setSampleBufferDelegate(tap, queue: DispatchQueue(label: "jarvis.mic"))
        guard session.canAddInput(input), session.canAddOutput(output) else {
            return Started(session: nil, tap: nil, problem: "I couldn't start the microphone “\(wanted.name)”.", name: wanted.name)
        }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
        guard session.isRunning else {
            return Started(session: nil, tap: nil, problem: "The microphone “\(wanted.name)” didn't start. Pick another under Jarvis settings > Microphone.", name: wanted.name)
        }
        return Started(session: session, tap: tap, problem: nil, name: wanted.name, uid: wanted.uid)
    }

    /// True when a laptop's lid is closed (clamshell mode).
    nonisolated private static func clamshellClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (value as? Bool) ?? false
    }

    /// If the microphone delivers no audio at all within a moment, tries the next one.
    private func watchForAudio(_ mine: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard let self, self.isListening, self.session == mine, !self.heardSpeech,
                  let tap = self.micTap, tap.bufferCount == 0, let request = self.request else { return }
            self.skippedUIDs.insert(self.usedMicUID)
            self.capture?.stopRunning()
            let wantedUID = UserDefaults.standard.string(forKey: Self.micKey) ?? ""
            let skipped = self.skippedUIDs
            let box = RequestBox(request: request)
            let next = await Task.detached(priority: .userInitiated) { Self.buildCapture(request: box.request, preferredUID: wantedUID, skipping: skipped) }.value
            guard self.isListening, self.session == mine else { next.session?.stopRunning(); return }
            guard let started = next.session else {
                self.report(next.problem ?? "I couldn't find a microphone that gives audio.")
                self.stop(submit: false)
                return
            }
            self.capture = started
            self.micTap = next.tap
            self.usedMicName = next.name
            self.usedMicUID = next.uid
            self.watchForAudio(mine)
        }
    }
}

/// Hands the microphone's audio to the speech recognizer.
final class MicTap: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    init(request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
    private let lock = NSLock()
    private var count = 0
    /// How many audio buffers have arrived, to notice a microphone that is silent because it can't be used.
    var bufferCount: Int { lock.lock(); defer { lock.unlock() }; return count }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); count += 1; lock.unlock()
        request.appendAudioSampleBuffer(sampleBuffer)
    }
}

// MARK: - Remembered approvals

/// Things you said yes to once, remembered by kind (the program, the script, the app) so the same sort of request
/// doesn't ask again. Nothing that types for you, trashes files or sends anything is remembered, and risky programs
/// like rm, mv and sudo are only remembered for the exact command.
enum JarvisApprovals {
    private static let key = "jarvisApprovals"
    static let neverRemembered: Set<String> = ["move_to_trash", "type_text", "mail_draft", "schedule_ask", "delete_routine", "shelf_clear"]

    /// Programs whose approval is only ever for the exact command, never for the program in general.
    private static let exactOnly: Set<String> = ["rm", "mv", "sudo", "dd", "chmod", "chown", "kill", "killall", "pkill", "curl", "wget", "ssh", "scp",
                                                 "diskutil", "launchctl", "osascript", "defaults", "security", "networksetup", "pmset", "shutdown", "reboot",
                                                 "env", "xargs", "sh", "bash", "zsh", "python", "python3", "node", "ruby", "perl", "find", "eval", "exec", "nohup", "open", "tee", "ditto", "cp", "rsync", "ln", "tccutil", "csrutil"]

    /// What an approval covers. Most things cover the same kind of request, not just the identical wording: a shell
    /// program (and its subcommand for git, brew and the like), a script by name, an app by name.
    static func signature(_ tool: String, _ args: [String: String]) -> String {
        switch tool {
        case "run_script":
            return "run_script|" + (args["name"] ?? "").lowercased()
        case "run_shell":
            let command = (args["command"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Anything beyond plain words, paths and simple flags (newlines, `&`, `<`, `$`, quotes, globs, braces, subshells...)
            // is only ever approved for that exact command, so an approval for `ls` can't be stretched to `ls x\nrm -rf ~`.
            let plain = command.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " _./:=@%+,-".unicodeScalars.contains($0)) }
            let words = command.split(separator: " ").map(String.init)
            guard plain, let first = words.first, !exactOnly.contains((first as NSString).lastPathComponent),
                  !first.contains("/") else { return "run_shell|exact|" + command }
            let program = first
            let withSub = ["git", "brew", "npm", "pnpm", "yarn", "pip", "pip3", "cargo", "swift", "xcodebuild", "docker", "make"]
            if withSub.contains(program), words.count > 1, !words[1].hasPrefix("-") { return "run_shell|\(program) \(words[1])" }
            return "run_shell|\(program)"
        case "quit_app", "kill_process":
            return tool + "|" + (args["name"] ?? "").lowercased()
        default:
            return tool + "|" + args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        }
    }

    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func isApproved(_ tool: String, _ args: [String: String]) -> Bool {
        !neverRemembered.contains(tool) && all.contains(signature(tool, args))
    }

    static func remember(_ tool: String, _ args: [String: String]) {
        guard !neverRemembered.contains(tool) else { return }
        var list = all
        let s = signature(tool, args)
        if !list.contains(s) { list.append(String(s.prefix(600))) }
        UserDefaults.standard.set(Array(list.suffix(200)), forKey: key)
    }

    static func forgetAll() { UserDefaults.standard.removeObject(forKey: key) }
}
