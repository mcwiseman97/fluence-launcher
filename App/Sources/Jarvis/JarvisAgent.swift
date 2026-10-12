import AVFoundation
import AppKit
import FluenceAI
import FluenceTools
import Observation

/// One line in the conversation as the person sees it.
struct JarvisLine: Identifiable, Equatable {
    enum Kind { case you, jarvis, action, result, problem }
    let id = UUID()
    var kind: Kind
    var text: String
}

/// Something that needs a yes before it runs.
struct JarvisConfirmation: Identifiable {
    let id = UUID()
    var title: String
    var reason: String
}

enum JarvisState: Equatable { case idle, listening, thinking, acting, speaking }

/// The assistant: reads what you asked, asks the model what to do, runs tools (asking first when it matters) and
/// reports back. It speaks to any model the Ask AI settings can reach, with plain JSON steps rather than a
/// provider's own tool format.
@MainActor
@Observable
final class JarvisAgent: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = JarvisAgent()

    static let speakKey = "jarvisSpeaks"
    static let dictationKey = "jarvisDictationShortcut"
    static let autoSendKey = "jarvisAutoSend"
    static let characterKey = "jarvisCharacter"

    private(set) var lines: [JarvisLine] = []
    private(set) var state: JarvisState = .idle
    private(set) var confirmation: JarvisConfirmation?
    var draft = ""

    @ObservationIgnored private var history: [ChatTurn] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private let voice = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var speechTask: Task<Void, Never>?
    private static let maxSteps = 8

    override init() {
        super.init()
        voice.delegate = self
    }

    var speaks: Bool { UserDefaults.standard.object(forKey: Self.speakKey) as? Bool ?? true }
    var isBusy: Bool { state == .thinking || state == .acting }

    // MARK: Prompt

    private var systemPrompt: String {
        let now = DateFormatter()
        now.dateFormat = "EEEE, MMMM d, yyyy, h:mm a"
        return """
        You are Jarvis, a capable assistant that lives on the user's Mac and controls it for them. Be brief, warm and \
        direct. The current date and time is \(now.string(from: Date())).

        You act by replying with exactly one JSON object and nothing else. Two shapes:
        {"tool": "<name>", "args": {"<arg>": "<value>"}, "say": "<one short sentence about what you are doing>"}
        {"final": "<your answer to the user, plain text, one to three sentences>"}

        After a tool runs you will get its result as the next message, and you can call another tool or give the final \
        answer. Use as few steps as you can. Work out the answer yourself when no tool is needed. Never invent results.

        Tools:
        \(JarvisTools.toolList)

        Rules:
        - Prefer the specific tools (set_timer, add_reminder, open_url) over run_shell.
        - Ask the user in your final answer when something is unclear, rather than guessing at anything destructive.
        - Never try to get around a refusal or a "no" from the user. Do not run commands that delete, erase, install \
          software or change system settings unless the user clearly asked for exactly that.
        - Dates for add_reminder go as YYYY-MM-DD HH:MM in the user's local time.
        - Values in args are strings or numbers.
        """
    }

    // MARK: Running

    func submit(_ text: String? = nil) {
        let request = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isBusy else { return }
        draft = ""
        stopSpeaking()
        lines.append(JarvisLine(kind: .you, text: request))
        history.append(ChatTurn(role: .user, content: request))
        if history.count > 24 { history.removeFirst(history.count - 24) }
        state = .thinking
        task = Task { [weak self] in await self?.loop() }
    }

    func stop() {
        task?.cancel()
        task = nil
        stopSpeaking()
        if let answer { self.answer = nil; confirmation = nil; answer.resume(returning: false) }
        state = .idle
    }

    func clear() {
        stop()
        lines = []
        history = []
    }

    func answerConfirmation(_ allow: Bool) {
        guard let answer else { return }
        self.answer = nil
        confirmation = nil
        state = .acting
        answer.resume(returning: allow)
    }

    private func loop() async {
        let settings = AISettings.shared
        let provider = settings.resolvedDefault
        guard settings.isUsable(provider) else {
            fail("Add an API key (or start a local model) in Settings › Ask AI first.")
            return
        }
        let client = settings.client(for: provider)
        let model = provider.model
        for step in 0..<Self.maxSteps {
            if Task.isCancelled { return }
            state = .thinking
            var reply = ""
            do {
                for try await piece in client.stream(turns: history, system: systemPrompt, model: model) { reply += piece }
            } catch {
                fail("I couldn't reach the model: \(error.localizedDescription)")
                return
            }
            if Task.isCancelled { return }
            history.append(ChatTurn(role: .assistant, content: reply))
            switch JarvisParser.parse(reply) {
            case .final(let answer):
                lines.append(JarvisLine(kind: .jarvis, text: answer))
                finish(speaking: answer)
                return
            case .call(let tool, let args, let say):
                state = .acting
                if let say, !say.isEmpty { lines.append(JarvisLine(kind: .jarvis, text: say)) }
                let result = await execute(tool, args)
                if Task.isCancelled { return }
                history.append(ChatTurn(role: .user, content: "Tool result for \(tool): \(result)"))
                if step == Self.maxSteps - 1 {
                    lines.append(JarvisLine(kind: .problem, text: "I stopped after \(Self.maxSteps) steps."))
                }
            }
        }
        state = .idle
    }

    private func execute(_ tool: String, _ args: [String: String]) async -> String {
        let summary = JarvisTools.describe(tool, args)
        switch JarvisTools.risk(tool, args) {
        case .blocked(let reason):
            lines.append(JarvisLine(kind: .problem, text: "Refused: \(summary). \(reason)"))
            return "Refused. \(reason) Do not retry this. Tell the user it was refused and why."
        case .confirm(let reason):
            lines.append(JarvisLine(kind: .action, text: summary))
            confirmation = JarvisConfirmation(title: summary, reason: reason)
            state = .listening == state ? state : .acting
            let allowed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                answer = continuation
            }
            if !allowed {
                lines.append(JarvisLine(kind: .problem, text: "You said no."))
                return "The user declined. Do not run it or anything like it. Acknowledge and ask what they would like instead."
            }
        case .safe:
            lines.append(JarvisLine(kind: .action, text: summary))
        }
        let result = await JarvisTools.run(tool, args)
        lines.append(JarvisLine(kind: .result, text: String(result.prefix(400))))
        return result
    }

    private func fail(_ message: String) {
        lines.append(JarvisLine(kind: .problem, text: message))
        state = .idle
    }

    fileprivate func releaseAudio() {
        player = nil
        speechTask = nil
    }

    private func stopSpeaking() {
        speechTask?.cancel()
        speechTask = nil
        player?.stop()
        player = nil
        voice.stopSpeaking(at: .immediate)
    }

    /// Reads the answer aloud: the local Kokoro model first, then edge-tts, Azure Speech, and the Mac's own voice.
    private func finish(speaking text: String) {
        guard speaks, !text.isEmpty else { state = .idle; return }
        state = .speaking
        speechTask = Task { [weak self] in
            guard let self else { return }
            var data = try? await JarvisVoice.synthesizeKokoro(text)
            if data == nil, !Task.isCancelled { data = try? await JarvisVoice.synthesizeLocally(text) }
            if data == nil, !Task.isCancelled { data = try? await JarvisVoice.synthesize(text) }
            if let data, !Task.isCancelled, let player = try? AVAudioPlayer(data: data) {
                self.player = player
                player.delegate = self
                player.play()
                return
            }
            if Task.isCancelled { return }
            self.speakWithSystemVoice(text)
        }
    }

    private func speakWithSystemVoice(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = 0.5
        utterance.voice = JarvisVoice.systemVoice()
        voice.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { if JarvisAgent.shared.state == .speaking { JarvisAgent.shared.state = .idle } }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // Done: let go of the audio so nothing stays in memory between answers.
        MainActor.assumeIsolated {
            JarvisAgent.shared.releaseAudio()
            if JarvisAgent.shared.state == .speaking { JarvisAgent.shared.state = .idle }
        }
    }

    // MARK: Dictation with Superwhisper

    /// The person's own dictation shortcut (a Shortcut that toggles Superwhisper). Falls back to any shortcut with
    /// "superwhisper" in its name.
    var dictationShortcut: String? {
        if let saved = UserDefaults.standard.string(forKey: Self.dictationKey), !saved.isEmpty { return saved }
        return ShortcutsLibrary.shared.names.first { $0.lowercased().contains("superwhisper") }
    }

    /// Starts or stops Superwhisper, which types what it hears into the focused field: Jarvis's own text box.
    func toggleDictation() {
        guard let name = dictationShortcut else { return }
        state = state == .listening ? .idle : .listening
        Task { _ = await ShortcutsLibrary.run(name, input: nil) }
    }
}
