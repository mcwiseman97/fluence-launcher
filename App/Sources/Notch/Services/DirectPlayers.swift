import AppKit
import Observation

/// A music player the notch can be pointed at on purpose, whatever macOS currently lists as "now playing".
enum NotchPlayerSource: Hashable, Identifiable {
    /// Follows whatever macOS says is playing.
    case automatic
    case lofi
    case app(bundleID: String)

    var id: String {
        switch self {
        case .automatic: "automatic"
        case .lofi: "lofi"
        case .app(let bundle): bundle
        }
    }

    init(stored: String) {
        switch stored {
        case "", "automatic": self = .automatic
        case "lofi": self = .lofi
        default: self = .app(bundleID: stored)
        }
    }

    /// Players that can be read and controlled directly, with their own scripting.
    static let appleMusic = "com.apple.Music"
    /// The menu bar Apple Music player. It has no scripting, so it is read and controlled through macOS's Now Playing.
    /// The notch follows it unless another source is picked.
    static let musicPop = "com.bendansby.musicpop"
    static let spotify = "com.spotify.client"

    /// Players worth offering by name when they are installed.
    static let knownPlayers: [(bundle: String, name: String, symbol: String)] = [
        (musicPop, "MusicPop", "music.note.list"),
        ("com.apple.Music", "Apple Music", "music.note"),
        ("com.spotify.client", "Spotify", "waveform"),
        ("tv.plex.desktop", "Plex", "play.rectangle.fill"),
        ("com.plexapp.plexmediaplayer", "Plex HTPC", "play.rectangle.fill"),
        ("com.coppertino.Vox", "VOX", "headphones"),
        ("org.videolan.vlc", "VLC", "play.circle.fill"),
        ("com.netease.163music", "NetEase Cloud Music", "music.quarternote.3"),
    ]
}

/// Reads and controls Apple Music and Spotify through their own scripting, so they can be chosen as the source even
/// while another app (a browser tab, say) is what macOS lists as playing. Scripts run in `osascript` off the main
/// thread; a player that is not running is never launched by a poll.
@MainActor
@Observable
final class DirectPlayerService {
    static let shared = DirectPlayerService()

    private(set) var track: NowPlayingTrack?
    private(set) var artwork: NSImage?
    private(set) var palette = ArtworkPalette.neutral
    /// Set when macOS refused the automation permission, so the page can say how to allow it.
    private(set) var permissionProblem: String?

    @ObservationIgnored private var bundleID: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var playerObserver: NSObjectProtocol?
    @ObservationIgnored private var announceTask: Task<Void, Never>?
    @ObservationIgnored private var artworkKey = ""

    var isAttached: Bool { bundleID != nil }

    /// Starts reading `bundleID`, or stops when it is nil or not a scriptable player.
    func attach(to bundleID: String?) {
        guard bundleID != self.bundleID else { return }
        timer?.invalidate()
        timer = nil
        if let playerObserver { DistributedNotificationCenter.default().removeObserver(playerObserver) }
        playerObserver = nil
        self.bundleID = nil
        track = nil
        artwork = nil
        artworkKey = ""
        permissionProblem = nil
        guard let bundleID, [NotchPlayerSource.appleMusic, NotchPlayerSource.spotify].contains(bundleID) else { return }
        self.bundleID = bundleID
        // Both players announce every change (track, play/pause, seek) as a distributed notification, so the script only
        // runs then. A slow timer remains as a safety net for a missed announcement.
        let name = bundleID == NotchPlayerSource.spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo"
        playerObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DirectPlayerService.shared.announced() }
        }
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            FeatureMeter.shared.time(.notchMedia) { MainActor.assumeIsolated { DirectPlayerService.shared.poll() } }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    func detach() { attach(to: nil) }

    // MARK: Reading

    private var isRunning: Bool {
        guard let bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// A change was announced; a short wait folds a burst of announcements into one script run.
    private func announced() {
        announceTask?.cancel()
        announceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.poll()
        }
    }

    private func poll() {
        guard let bundleID, !polling else { return }
        guard isRunning else {
            if track != nil { track = nil; artwork = nil; artworkKey = "" }
            return
        }
        polling = true
        let script = Self.stateScript(for: bundleID)
        Task {
            let result = await Self.run(script)
            polling = false
            guard self.bundleID == bundleID else { return }
            handle(result, bundleID: bundleID)
        }
    }

    private func handle(_ result: ScriptResult, bundleID: String) {
        if result.denied {
            permissionProblem = String(localized: "Allow Fluence to control \(bundleID == NotchPlayerSource.appleMusic ? "Music" : "Spotify") in System Settings › Privacy & Security › Automation.")
            track = nil
            return
        }
        permissionProblem = nil
        let parts = result.output.components(separatedBy: "|||")
        guard parts.count >= 7, parts[0] != "stopped" else {
            track = nil
            artwork = nil
            artworkKey = ""
            return
        }
        let playing = parts[0] == "playing"
        let duration = (Double(parts[4]) ?? 0) / (bundleID == NotchPlayerSource.spotify ? 1000 : 1)
        let position = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        let key = [parts[1], parts[2], parts[3]].joined(separator: "\u{1f}")
        track = NowPlayingTrack(title: parts[1], artist: parts[2], album: parts[3], duration: duration, elapsedAtStamp: position,
                                stamp: Date(), rate: 1, isPlaying: playing, bundleID: bundleID, pid: 0, artworkID: key, source: .system)
        if key != artworkKey {
            artworkKey = key
            loadArtwork(for: bundleID, spotifyURL: parts[6])
        }
    }

    private func loadArtwork(for bundleID: String, spotifyURL: String) {
        let key = artworkKey
        Task {
            var data: Data?
            if bundleID == NotchPlayerSource.spotify {
                if let url = URL(string: spotifyURL), url.scheme == "https", url.host?.hasSuffix("scdn.co") == true {
                    data = try? await URLSession.shared.data(from: url).0
                }
            } else {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("fluence-art-\(UUID().uuidString).dat")
                _ = await Self.run("""
                tell application id "com.apple.Music"
                    set d to raw data of artwork 1 of current track
                end tell
                set f to open for access POSIX file "\(file.path)" with write permission
                set eof f to 0
                write d to f
                close access f
                """)
                data = try? Data(contentsOf: file)
                try? FileManager.default.removeItem(at: file)
            }
            guard artworkKey == key else { return }
            if let data, let image = NSImage(data: data) {
                artwork = image
                let palette = await Task.detached { ArtworkPalette.extract(from: data) }.value
                if artworkKey == key { self.palette = palette }
            } else {
                artwork = nil
                palette = .neutral
            }
        }
    }

    // MARK: Control

    func togglePlayPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }

    func seek(to seconds: Double) {
        guard let bundleID else { return }
        command("set player position to \(String(format: "%.1f", max(seconds, 0)))")
        if var current = track {
            current.elapsedAtStamp = seconds
            current.stamp = Date()
            track = current
        }
        _ = bundleID
    }

    private func command(_ statement: String) {
        guard let bundleID, isRunning else { return }
        Task {
            _ = await Self.run("tell application id \"\(bundleID)\" to \(statement)")
            // Show the change at once, then confirm with a real read.
            poll()
        }
        guard var current = track else { return }
        current.elapsedAtStamp = current.elapsed()
        current.stamp = Date()
        if statement == "playpause" { current.isPlaying.toggle() }
        track = current
    }

    // MARK: Scripts

    private static func stateScript(for bundleID: String) -> String {
        if bundleID == NotchPlayerSource.spotify {
            return """
            tell application id "com.spotify.client"
                set s to player state as text
                if s is "stopped" then return "stopped"
                set t to current track
                return s & "|||" & (name of t) & "|||" & (artist of t) & "|||" & (album of t) & "|||" & ((duration of t) as text) & "|||" & ((player position) as text) & "|||" & (artwork url of t)
            end tell
            """
        }
        return """
        tell application id "com.apple.Music"
            set s to player state as text
            if s is "stopped" then return "stopped"
            set t to current track
            return s & "|||" & (name of t) & "|||" & (artist of t) & "|||" & (album of t) & "|||" & ((duration of t) as text) & "|||" & ((player position) as text) & "|||"
        end tell
        """
    }

    struct ScriptResult: Sendable {
        var output: String
        var denied: Bool
    }

    /// Runs AppleScript in `osascript` with a time limit, away from the main thread.
    nonisolated static func run(_ script: String) async -> ScriptResult {
        await Task.detached(priority: .utility) { () -> ScriptResult in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return ScriptResult(output: "", denied: false) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if process.isRunning { process.terminate() } }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errorData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(decoding: errorData, as: UTF8.self)
            let denied = message.contains("-1743") || message.localizedCaseInsensitiveContains("not authorized")
            return ScriptResult(output: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), denied: denied)
        }.value
    }
}
