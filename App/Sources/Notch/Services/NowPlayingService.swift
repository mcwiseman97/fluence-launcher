import AppKit
import Observation

/// What is playing anywhere on the Mac (Music, Spotify, Plex, NetEase Cloud Music, VOX, VLC, browsers…) as macOS's
/// Now Playing reports it, or Fluence's own Lofi player.
struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    /// The elapsed time when `stamp` was taken; the playhead moves on from there at `rate`.
    var elapsedAtStamp: Double
    var stamp: Date
    var rate: Double
    var isPlaying: Bool
    var bundleID: String?
    var pid: pid_t
    var artworkID: String?
    var source: Source

    enum Source: Equatable { case system, lofi }

    func elapsed(at date: Date = Date()) -> Double {
        let moved = isPlaying ? date.timeIntervalSince(stamp) * max(rate, 0) : 0
        return min(max(elapsedAtStamp + moved, 0), duration > 0 ? duration : .greatestFiniteMagnitude)
    }

    var progress: Double { duration > 0 ? elapsed() / duration : 0 }
}

/// Reads Now Playing through Fluence's bridge (see `FluenceNowPlayingAdapter.m`), which runs inside the system Perl
/// because macOS only answers Apple's own processes. The bridge is restarted if it exits, with a growing pause so a
/// broken setup never spins.
@MainActor
@Observable
final class NowPlayingService {
    static let shared = NowPlayingService()

    /// MediaRemote command numbers.
    enum Command: Int {
        case play = 0, pause = 1, togglePlayPause = 2, stop = 3, nextTrack = 4, previousTrack = 5
        case skipForward = 17, skipBackward = 18
    }

    private(set) var systemTrack: NowPlayingTrack?
    private(set) var systemArtwork: NSImage?
    private(set) var systemPalette = ArtworkPalette.neutral
    private(set) var bridgeProblem: String?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var restartDelay: Double = 1
    @ObservationIgnored private var running = false
    @ObservationIgnored private var lastArtworkID: String?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    /// Which player the notch shows. Changing it points the media page, the strip and the controls at that player.
    var source: NotchPlayerSource {
        get { NotchPlayerSource(stored: NotchPreferences.shared.data.mediaSource) }
        set {
            NotchPreferences.shared.data.mediaSource = newValue == .automatic ? "" : newValue.id
            applySource()
        }
    }

    /// Attaches the direct reader when the chosen player is one it can script.
    func applySource() {
        if case .app(let bundle) = source, [NotchPlayerSource.appleMusic, NotchPlayerSource.spotify].contains(bundle) {
            DirectPlayerService.shared.attach(to: bundle)
        } else {
            DirectPlayerService.shared.detach()
        }
    }

    /// Picks a player, starting it if it isn't open.
    func choose(_ new: NotchPlayerSource) {
        source = new
        if case .app(let bundle) = new, NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
    }

    /// Whether the chosen player is playing something macOS isn't reporting (or isn't scriptable), for the empty state.
    var sourceName: String {
        switch source {
        case .automatic: String(localized: "Automatic")
        case .lofi: "Fluence Lofi"
        case .app(let bundle):
            NotchPlayerSource.knownPlayers.first { $0.bundle == bundle }?.name
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map {
                    FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
                } ?? bundle
        }
    }

    var artwork: NSImage? { showsDirectTrack ? DirectPlayerService.shared.artwork : systemArtwork }
    var palette: ArtworkPalette { showsDirectTrack ? DirectPlayerService.shared.palette : systemPalette }

    private var usesDirectPlayer: Bool { DirectPlayerService.shared.isAttached }

    /// Whether the shown track is the direct reader's (Apple Music or Spotify scripting) rather than macOS's.
    private var showsDirectTrack: Bool {
        guard usesDirectPlayer, let shown = track, let direct = DirectPlayerService.shared.track else { return false }
        return shown == direct
    }

    /// The track the notch shows for the chosen source. A pinned source that has nothing to show doesn't hide what
    /// macOS says is playing right now (a menu bar player such as MusicPop, say): the notch follows that instead.
    var track: NowPlayingTrack? {
        switch source {
        case .automatic: return autoTrack
        case .lofi:
            if let lofiTrack, lofiTrack.isPlaying { return lofiTrack }
            if let systemTrack, systemTrack.isPlaying { return systemTrack }
            return lofiTrack
        case .app(let bundle):
            if usesDirectPlayer, let direct = DirectPlayerService.shared.track, direct.isPlaying { return direct }
            // Other players are shown only while macOS reports them as the one playing.
            if !usesDirectPlayer, let systemTrack, systemTrack.bundleID == bundle { return systemTrack }
            if let systemTrack, systemTrack.isPlaying, systemTrack.bundleID != bundle { return systemTrack }
            if let lofiTrack, lofiTrack.isPlaying { return lofiTrack }
            return usesDirectPlayer ? DirectPlayerService.shared.track : lofiTrack
        }
    }

    private var lofiTrack: NowPlayingTrack? {
        let lofi = LofiPlayer.shared
        guard lofi.isPlaying || lofi.elapsed > 0, lofi.tracks.indices.contains(lofi.index) else { return nil }
        let song = lofi.tracks[lofi.index]
        return NowPlayingTrack(title: song.title, artist: song.artist, album: "Fluence Lofi", duration: lofi.duration,
                               elapsedAtStamp: lofi.elapsed, stamp: Date(), rate: 1, isPlaying: lofi.isPlaying,
                               bundleID: Bundle.main.bundleIdentifier, pid: getpid(), artworkID: nil, source: .lofi)
    }

    /// What the system is playing, or Lofi when only Lofi is.
    private var autoTrack: NowPlayingTrack? {
        if let systemTrack, systemTrack.isPlaying || !LofiPlayer.shared.isPlaying { return systemTrack }
        return lofiTrack ?? systemTrack
    }

    var isPlaying: Bool { track?.isPlaying ?? false }

    /// The app that is playing, for its icon and name.
    var playerApp: NSRunningApplication? {
        guard let track, track.source == .system else { return nil }
        if track.pid > 0, let app = NSRunningApplication(processIdentifier: track.pid), app.activationPolicy == .regular { return app }
        guard let bundle = track.bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
    }

    /// The player's name, from the running app or its bundle on disk.
    var playerName: String? {
        if track?.source == .lofi { return "Fluence Lofi" }
        if let name = playerApp?.localizedName { return name }
        guard let bundle = track?.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return track?.bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    var playerIcon: NSImage? {
        if track?.source == .lofi { return NSImage(systemSymbolName: "headphones", accessibilityDescription: nil) }
        if let app = playerApp { return app.icon }
        guard let bundle = track?.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // MARK: Bridge

    /// The notch and the Fluence Dock's now-playing tile read the same service; it runs while either wants it.
    @ObservationIgnored private var notchWants = false
    @ObservationIgnored private var dockWants = false

    func start() {
        notchWants = true
        begin()
    }

    func stop() {
        notchWants = false
        if !dockWants { end() }
    }

    /// The dock holds the service open while a now-playing tile is on a dock.
    func setDockLease(_ on: Bool) {
        guard dockWants != on else { return }
        dockWants = on
        if on { begin() } else if !notchWants { end() }
    }

    private func begin() {
        guard !running else { return }
        running = true
        applySource()
        if CommandLine.arguments.contains("--notch-fake-media") { loadFake(); return }
        launchBridge()
        // When the player quits, ask for the state at once instead of waiting for the bridge's heartbeat.
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                                                object: nil, queue: .main) { note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                let service = NowPlayingService.shared
                if let pid, pid == service.systemTrack?.pid { service.write("refresh\n") }
            }
        }
    }

    private func end() {
        running = false
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        terminationObserver = nil
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
    }

    private func bridgeFiles() -> (script: URL, library: URL)? {
        guard let script = Bundle.main.url(forResource: "now-playing", withExtension: "pl", subdirectory: "NowPlaying") else { return nil }
        // Embedded as a resource (it is never linked into the app itself).
        let candidates = [Bundle.main.resourceURL, Bundle.main.privateFrameworksURL].compactMap { $0?.appendingPathComponent("FluenceNowPlaying.dylib") }
        guard let library = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return (script, library)
    }

    private func launchBridge() {
        guard running else { return }
        guard let files = bridgeFiles() else {
            bridgeProblem = String(localized: "The Now Playing bridge is missing from the app.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [files.script.path, files.library.path]
        // A clean environment: no PERL5LIB or similar from the shell can change what Perl loads.
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let output = Pipe(), commands = Pipe()
        process.standardOutput = output
        process.standardInput = commands
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            Task { @MainActor in NowPlayingService.shared.receive(data) }
        }
        process.terminationHandler = { _ in
            Task { @MainActor in NowPlayingService.shared.bridgeEnded() }
        }
        do {
            try process.run()
            self.process = process
            input = commands.fileHandleForWriting
        } catch {
            bridgeProblem = error.localizedDescription
        }
    }

    private func bridgeEnded() {
        process = nil
        input = nil
        guard running else { return }
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        Task {
            try? await Task.sleep(for: .seconds(delay))
            self.launchBridge()
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        // A runaway line can't grow without limit.
        if buffer.count > 24 * 1024 * 1024 { buffer.removeAll() }
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(object)
        }
    }

    private func handle(_ object: [String: Any]) {
        switch object["type"] as? String {
        case "ready":
            restartDelay = 1
            bridgeProblem = nil
        case "error":
            bridgeProblem = object["message"] as? String
        case "state":
            apply(object)
        default:
            break
        }
    }

    private func apply(_ object: [String: Any]) {
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else {
            systemTrack = nil
            systemArtwork = nil
            systemPalette = .neutral
            lastArtworkID = nil
            return
        }
        let playing = (object["playing"] as? NSNumber)?.boolValue ?? false
        let rate = number("rate") ?? (playing ? 1 : 0)
        let stamp = number("timestamp").map { Date(timeIntervalSince1970: $0) } ?? Date()
        let bundle = (object["parentBundle"] as? String) ?? (object["bundle"] as? String)
        let artworkID = object["artworkID"] as? String
        systemTrack = NowPlayingTrack(
            title: title, artist: object["artist"] as? String ?? "", album: object["album"] as? String ?? "",
            duration: number("duration") ?? 0, elapsedAtStamp: number("elapsed") ?? 0, stamp: stamp,
            rate: rate, isPlaying: playing && rate > 0, bundleID: bundle,
            pid: pid_t((object["pid"] as? NSNumber)?.int32Value ?? 0), artworkID: artworkID, source: .system)
        if let encoded = object["artwork"] as? String, let data = Data(base64Encoded: encoded), let image = NSImage(data: data) {
            systemArtwork = image
            lastArtworkID = artworkID
            Task.detached(priority: .utility) {
                let palette = ArtworkPalette.extract(from: data)
                await MainActor.run { NowPlayingService.shared.systemPalette = palette }
            }
        } else if artworkID == nil {
            systemArtwork = nil
            systemPalette = .neutral
            lastArtworkID = nil
        }
    }

    // MARK: Control

    func send(_ command: Command) {
        if showsDirectTrack {
            let direct = DirectPlayerService.shared
            switch command {
            case .togglePlayPause, .play, .pause, .stop: direct.togglePlayPause()
            case .nextTrack, .skipForward: direct.next()
            case .previousTrack, .skipBackward: direct.previous()
            }
            return
        }
        if track?.source == .lofi {
            let lofi = LofiPlayer.shared
            switch command {
            case .togglePlayPause: lofi.togglePlay()
            case .play: lofi.play()
            case .pause, .stop: lofi.pause()
            case .nextTrack, .skipForward: lofi.next()
            case .previousTrack, .skipBackward: lofi.previous()
            }
            return
        }
        if CommandLine.arguments.contains("--notch-fake-media") { fakeCommand(command); return }
        write("cmd \(command.rawValue)\n")
        // Show the change at once; the bridge confirms it a moment later.
        if var track = systemTrack {
            switch command {
            case .togglePlayPause: track.elapsedAtStamp = track.elapsed(); track.stamp = Date(); track.isPlaying.toggle()
            case .play: track.elapsedAtStamp = track.elapsed(); track.stamp = Date(); track.isPlaying = true
            case .pause: track.elapsedAtStamp = track.elapsed(); track.stamp = Date(); track.isPlaying = false
            default: break
            }
            if track.isPlaying, track.rate <= 0 { track.rate = 1 }
            systemTrack = track
        }
    }

    func seek(to fraction: Double) {
        guard let track else { return }
        let seconds = max(0, min(fraction, 1)) * track.duration
        if track.source == .lofi { LofiPlayer.shared.seek(to: fraction); return }
        if showsDirectTrack { DirectPlayerService.shared.seek(to: seconds); return }
        write(String(format: "seek %.2f\n", seconds))
        var moved = track
        moved.elapsedAtStamp = seconds
        moved.stamp = Date()
        systemTrack = moved
    }

    func openPlayer() {
        if track?.source == .lofi { NotchController.shared.expand(to: .media); return }
        guard let bundle = track?.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func write(_ text: String) {
        guard let input else { return }
        do { try input.write(contentsOf: Data(text.utf8)) } catch { self.input = nil }
    }

    // MARK: Test data

    /// `--notch-fake-media` plays a made-up song, so the media module can be checked without sound.
    private func loadFake() {
        systemTrack = NowPlayingTrack(title: "Midnight City", artist: "M83", album: "Hurry Up, We're Dreaming", duration: 243,
                                      elapsedAtStamp: 61, stamp: Date(), rate: 1, isPlaying: true, bundleID: "com.apple.Music",
                                      pid: 0, artworkID: "fake", source: .system)
        // `--notch-fake-wide` makes the cover a letterboxed 16:9 thumbnail, as a video site supplies.
        let wide = CommandLine.arguments.contains("--notch-fake-wide")
        let size = wide ? NSSize(width: 640, height: 360) : NSSize(width: 300, height: 300)
        let image = NSImage(size: size, flipped: false) { rect in
            if wide {
                NSColor.black.setFill(); rect.fill()
                let band = rect.insetBy(dx: 0, dy: 48)
                NSGradient(colors: [NSColor(red: 0.95, green: 0.35, blue: 0.55, alpha: 1), NSColor(red: 0.25, green: 0.2, blue: 0.75, alpha: 1)])?
                    .draw(in: band, angle: -45)
                NSAttributedString(string: "not even close", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.white])
                    .draw(at: NSPoint(x: 40, y: 250))
                return true
            }
            NSGradient(colors: [NSColor(red: 0.95, green: 0.35, blue: 0.55, alpha: 1), NSColor(red: 0.25, green: 0.2, blue: 0.75, alpha: 1)])?
                .draw(in: rect, angle: -45)
            return true
        }
        systemArtwork = image
        if let tiff = image.tiffRepresentation { systemPalette = ArtworkPalette.extract(from: tiff) }
    }

    private func fakeCommand(_ command: Command) {
        guard var track = systemTrack else { return }
        track.elapsedAtStamp = track.elapsed()
        track.stamp = Date()
        switch command {
        case .togglePlayPause: track.isPlaying.toggle()
        case .play: track.isPlaying = true
        case .pause, .stop: track.isPlaying = false
        case .nextTrack, .skipForward: track.title = track.title == "Midnight City" ? "Wait" : "Midnight City"; track.elapsedAtStamp = 0
        case .previousTrack, .skipBackward: track.elapsedAtStamp = 0
        }
        systemTrack = track
    }
}
