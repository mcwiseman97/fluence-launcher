import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A fast path for plain commands ("set a ten minute timer", "turn the music down to 30") that uses Apple's on-device
/// language model, where this Mac has it. It runs nothing but the same safe tools the typed fast path runs, never
/// sends anything off the Mac, and gives up after a few seconds so a normal answer is never held up. Anything it
/// isn't sure of goes to the normal assistant.
enum JarvisLocalModel {
    static let enabledKey = "jarvisLocalFastPath"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Whether the on-device model can answer right now.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    static func classify(_ request: String) async -> (tool: String, args: [String: String], reply: String)? {
        #if canImport(FoundationModels)
        guard isEnabled, request.count <= 90, !request.contains("\n"), #available(macOS 26.0, *), isAvailable else { return nil }
        return await withTaskGroup(of: (tool: String, args: [String: String], reply: String)?.self) { group in
            group.addTask { await Local.run(request) }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #else
        return nil
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @Generable
    enum Action {
        case setTimer, setVolume, setBrightness, darkModeOn, darkModeOff, pauseMusic, playMusic, nextSong, takeScreenshot
        /// Anything else, or anything that needs more than one of these.
        case other
    }

    @available(macOS 26.0, *)
    @Generable
    struct Intent {
        @Guide(description: "Which single simple command the person asked for, or other when it is anything else")
        var action: Action
        @Guide(description: "Timer length in minutes, only for a timer", .range(0...1440))
        var minutes: Double?
        @Guide(description: "Volume from 0 to 100, only for a volume change", .range(0...100))
        var percent: Int?
        @Guide(description: "Brightness from 0 to 100, only for a screen brightness change", .range(0...100))
        var brightness: Int?
    }

    @available(macOS 26.0, *)
    enum Local {
        static func mentions(_ request: String, _ words: [String]) -> Bool {
            let t = request.lowercased()
            return words.contains { t.contains($0) }
        }

        static func run(_ request: String) async -> (tool: String, args: [String: String], reply: String)? {
            let session = LanguageModelSession(instructions: """
                You turn one short spoken or typed command into one of a few simple Mac actions. Choose "other" for questions, \
                requests for writing, searching or anything not clearly one of the actions. Brightness is the screen, volume is sound: never mix them up. Never guess.
                """)
            guard let result = try? await session.respond(to: request, generating: Intent.self) else { return nil }
            let intent = result.content
            switch intent.action {
            case .setTimer:
                guard let minutes = intent.minutes, minutes > 0 else { return nil }
                return ("set_timer", ["seconds": String(Int(minutes * 60)), "label": "Timer"], "Timer set.")
            case .setBrightness:
                // Brightness and volume are never interchangeable: the request itself must be about the screen.
                guard Self.mentions(request, ["bright", "dim", "screen", "display"]), let level = intent.brightness ?? intent.percent, (0...100).contains(level) else { return nil }
                return ("set_brightness", ["percent": String(level)], "Brightness \(level)%.")
            case .setVolume:
                guard Self.mentions(request, ["volume", "sound", "loud", "quiet", "mute", "audio", "turn it up", "turn it down"]),
                      !Self.mentions(request, ["bright", "dim", "screen", "display"]) else { return nil }
                guard let percent = intent.percent, (0...100).contains(percent) else { return nil }
                return ("set_volume", ["percent": String(percent)], "Volume \(percent)%.")
            case .darkModeOn: return ("set_dark_mode", ["on": "true"], "Dark mode on.")
            case .darkModeOff: return ("set_dark_mode", ["on": "false"], "Dark mode off.")
            case .pauseMusic: return ("lofi", ["action": "pause"], "Paused.")
            case .playMusic: return ("lofi", ["action": "play"], "Playing.")
            case .nextSong: return ("lofi", ["action": "next"], "Next.")
            case .takeScreenshot: return ("screenshot", ["mode": "area"], "Screenshot started.")
            case .other: return nil
            }
        }
    }
    #endif
}
