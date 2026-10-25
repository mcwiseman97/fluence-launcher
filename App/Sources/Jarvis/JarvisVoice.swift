import AVFoundation
import FluenceAI
import Foundation

/// Where Jarvis's voice comes from. In order of preference:
///  1. The `edge-tts` command the person already has installed (pipx), with the Ava neural voice. It starts for each
///     answer, writes one small audio file and exits, so nothing stays loaded between answers.
///  2. Microsoft's Azure Speech service with the same voice, when a key has been added in Settings.
///  3. The Mac's own "Ava" voice, when it is installed (System Settings › Accessibility › Spoken Content).
///  4. The Mac's default voice for the system language.
enum JarvisVoice {
    static let regionKey = "jarvisAzureRegion"
    static let voiceKey = "jarvisAzureVoice"
    static let defaultVoice = "en-US-AvaNeural"
    static let account = "azure-speech-key"
    static let service = "com.mcwiseman.FluenceLauncher.speech"

    static var secrets: KeychainSecretStore {
        let args = CommandLine.arguments
        let override = args.firstIndex(of: "--keychain-service").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] + ".speech" : nil }
        return KeychainSecretStore(service: override ?? service)
    }

    static var azureKey: String? { secrets.secret(for: account) }
    static var region: String {
        let value = UserDefaults.standard.string(forKey: regionKey) ?? ""
        return value.isEmpty ? "eastus" : value
    }
    static var azureVoice: String {
        let value = UserDefaults.standard.string(forKey: voiceKey) ?? ""
        return value.isEmpty ? defaultVoice : value
    }

    enum Failure: Error { case noKey, rejected, offline, empty }

    // MARK: Local Kokoro model

    static let kokoroVoiceKey = "jarvisKokoroVoice"
    static let kokoroSpeedKey = "jarvisKokoroSpeed"
    static let kokoroVoices: [(id: String, name: String)] = [
        ("af_heart", "Heart (American, warm)"), ("af_bella", "Bella (American, bright)"), ("af_nicole", "Nicole (American, soft)"),
        ("af_sarah", "Sarah (American, clear)"), ("af_sky", "Sky (American, light)"), ("am_michael", "Michael (American, male)"),
        ("am_adam", "Adam (American, male)"), ("bf_emma", "Emma (British)"), ("bm_george", "George (British, male)"),
    ]

    private static var voiceFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/Voice", isDirectory: true)
    }
    private static var kokoroPython: URL { voiceFolder.appendingPathComponent("venv/bin/python") }
    private static var kokoroScript: URL { voiceFolder.appendingPathComponent("speak.py") }

    static var kokoroInstalled: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: kokoroPython.path) && fm.fileExists(atPath: kokoroScript.path)
            && (fm.fileExists(atPath: voiceFolder.appendingPathComponent("kokoro-v1.0.int8.onnx").path)
                || fm.fileExists(atPath: voiceFolder.appendingPathComponent("kokoro-v1.0.onnx").path))
    }

    /// Runs a speech-generation process and ends it right away if the surrounding task is cancelled (the person
    /// stopped Jarvis), so a long answer's synthesis doesn't keep using the CPU and memory.
    private static func runKillable(executable: String, arguments: [String], timeout: TimeInterval) async -> Int32 {
        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> Int32 in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                guard box.start(process) else { return -1 }
                let killer = DispatchWorkItem { box.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                process.waitUntilExit()
                killer.cancel()
                return process.terminationStatus
            }.value
        } onCancel: { box.terminate() }
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        func start(_ p: Process) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return false }
            guard (try? p.run()) != nil else { return false }
            process = p
            return true
        }
        func terminate() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    /// WAV audio for `text` from the local Kokoro model. The model is loaded for this one answer and the process
    /// exits straight after, so nothing stays in memory.
    static func synthesizeKokoro(_ text: String) async throws -> Data {
        guard kokoroInstalled else { throw Failure.noKey }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.empty }
        let id = UUID().uuidString
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-\(id).txt")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-\(id).wav")
        try clean.write(to: input, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
        let voice = UserDefaults.standard.string(forKey: kokoroVoiceKey).flatMap { $0.isEmpty ? nil : $0 } ?? "af_heart"
        let speed = UserDefaults.standard.double(forKey: kokoroSpeedKey)
        let python = kokoroPython.path, script = kokoroScript.path
        let status = await runKillable(executable: python, arguments: [script, "--text-file", input.path, "--out", output.path, "--voice", voice,
                                                                        "--speed", String(speed > 0.5 ? min(speed, 1.6) : 1.0)], timeout: 60)
        try Task.checkCancellation()
        guard status == 0, let data = try? Data(contentsOf: output), data.count > 1000 else { throw Failure.empty }
        return data
    }

    // MARK: Local edge-tts

    /// Where the `edge-tts` command is, if installed.
    static var edgeTTSPath: String? {
        let home = NSHomeDirectory()
        let candidates = [home + "/.local/bin/edge-tts", "/opt/homebrew/bin/edge-tts", "/usr/local/bin/edge-tts"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// MP3 audio for `text` from the local edge-tts command.
    static func synthesizeLocally(_ text: String) async throws -> Data {
        guard let path = edgeTTSPath else { throw Failure.noKey }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.empty }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-\(UUID().uuidString).mp3")
        let voice = azureVoice
        defer { try? FileManager.default.removeItem(at: output) }
        // Arguments go in as separate items (never through a shell), and the text is attached to its flag so a
        // leading dash can't be taken for another option.
        let status = await runKillable(executable: path, arguments: ["--voice", voice, "--text=" + clean, "--write-media", output.path], timeout: 25)
        try Task.checkCancellation()
        guard status == 0, let data = try? Data(contentsOf: output), data.count > 500 else { throw Failure.empty }
        return data
    }

    /// MP3 audio for `text` from Azure Speech.
    static func synthesize(_ text: String) async throws -> Data {
        guard let key = azureKey, !key.isEmpty else { throw Failure.noKey }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, region.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil,
              let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/v1") else { throw Failure.empty }
        let voice = azureVoice
        let escaped = clean.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let ssml = "<speak version='1.0' xml:lang='en-US'><voice name='\(voice)'>\(escaped)</voice></speak>"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.setValue("FluenceLauncher", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(ssml.utf8)
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch { throw Failure.offline }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 { throw Failure.rejected }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 500 else { throw Failure.empty }
        return data
    }

    /// The best installed Mac voice: Ava if present (premium first), else the system default for the language.
    static func systemVoice() -> AVSpeechSynthesisVoice? {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let ava = all.filter { $0.name.hasPrefix("Ava") && $0.language.hasPrefix("en") }
        if let best = ava.max(by: { $0.quality.rawValue < $1.quality.rawValue }) { return best }
        return AVSpeechSynthesisVoice(language: Locale.current.language.languageCode?.identifier ?? "en-US")
    }
}
