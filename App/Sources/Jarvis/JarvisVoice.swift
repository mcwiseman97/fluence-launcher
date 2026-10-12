import AVFoundation
import FluenceAI
import Foundation

/// Where Jarvis's voice comes from. In order of preference:
///  1. Microsoft's Azure Speech service with the Ava neural voice (the same voice Edge reads aloud with), when a
///     key has been added in Settings. This is Microsoft's own, supported service.
///  2. The Mac's own "Ava" voice, when it is installed (System Settings › Accessibility › Spoken Content).
///  3. The Mac's default voice for the system language.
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
