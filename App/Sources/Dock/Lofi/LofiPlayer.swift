import AVFoundation
import AppKit
import Observation

/// Plays the lofi playlist, song after song, looping back to the first after the last. Songs are downloaded once
/// into Application Support and played from there, so it works offline afterwards.
@MainActor
@Observable
final class LofiPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = LofiPlayer()

    private static let indexKey = "lofiIndex"
    private static let shuffleKey = "lofiShuffle"
    private static let remainingKey = "lofiRemaining"
    private static let volumeKey = "lofiVolume"

    let tracks = LofiLibrary.tracks
    private(set) var index: Int
    private(set) var isPlaying = false
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    private(set) var downloaded: Set<String> = []
    /// The track being fetched right now, and how far along it is (0…1).
    private(set) var fetching: String?
    private(set) var fetchProgress: Double = 0
    private(set) var message: String?
    /// Random order. Every song plays once per round before any plays again.
    private(set) var shuffle: Bool
    /// Songs still to play in this round, in the order they will come.
    var remaining: [Int] { _ = remainingRevision; return bag.remaining }
    @ObservationIgnored private var bag = LofiShuffleBag(count: LofiLibrary.tracks.count) {
        didSet { UserDefaults.standard.set(bag.remaining, forKey: Self.remainingKey); remainingRevision += 1 }
    }
    /// Bumped when the round changes, so views reading `remaining` update.
    private(set) var remainingRevision = 0
    @ObservationIgnored private var history: [Int] = []
    var volume: Double {
        didSet {
            UserDefaults.standard.set(volume, forKey: Self.volumeKey)
            player?.volume = Float(volume)
        }
    }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var starting = false

    override init() {
        let saved = UserDefaults.standard.integer(forKey: Self.indexKey)
        index = LofiLibrary.tracks.indices.contains(saved) ? saved : 0
        let defaults = UserDefaults.standard
        volume = defaults.object(forKey: Self.volumeKey) != nil ? min(max(defaults.double(forKey: Self.volumeKey), 0), 1) : 0.7
        duration = Double(LofiLibrary.tracks[saved >= 0 && saved < LofiLibrary.tracks.count ? saved : 0].seconds)
        shuffle = defaults.object(forKey: Self.shuffleKey) as? Bool ?? true
        super.init()
        // Pick up the round where it was left, if what was saved still makes sense.
        let count = LofiLibrary.tracks.count
        let kept = (defaults.array(forKey: Self.remainingKey) as? [Int] ?? []).filter { $0 >= 0 && $0 < count && $0 != index }
        bag.reset(Array(NSOrderedSet(array: kept)) as? [Int] ?? [])
        if shuffle, bag.remaining.isEmpty { bag.refill(excluding: index) }
        refreshDownloaded()
    }

    var current: LofiTrack { tracks[index] }
    var allDownloaded: Bool { downloaded.count == tracks.count }
    var remainingBytes: Int { tracks.filter { !downloaded.contains($0.id) }.map(\.bytes).reduce(0, +) }
    var savedBytes: Int { tracks.filter { downloaded.contains($0.id) }.map(\.bytes).reduce(0, +) }

    /// Deletes the saved songs except the one in use; they are fetched again when they come round.
    func freeUpSpace() {
        backgroundTask?.cancel()
        backgroundTask = nil
        for track in tracks where track.id != current.id || !isPlaying {
            if track.id == current.id, player != nil { continue }
            try? FileManager.default.removeItem(at: localURL(for: track))
        }
        refreshDownloaded()
    }

    // MARK: Library on disk

    private static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/Lofi", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    func localURL(for track: LofiTrack) -> URL { Self.folder.appendingPathComponent(track.id + ".mp3") }

    private func refreshDownloaded() {
        downloaded = Set(tracks.filter { track in
            let size = (try? FileManager.default.attributesOfItem(atPath: localURL(for: track).path)[.size] as? Int) ?? 0
            return size > 100_000
        }.map(\.id))
    }

    /// Downloads one track if it isn't here yet. Returns whether it is available.
    @discardableResult
    private func ensure(_ track: LofiTrack) async -> Bool {
        if downloaded.contains(track.id) { return true }
        guard let url = track.remoteURL else { return false }
        fetching = track.id
        fetchProgress = 0
        defer { fetching = nil }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let size = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? 0
            guard size > 100_000 else { throw URLError(.cannotParseResponse) }
            let target = localURL(for: track)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
            downloaded.insert(track.id)
            return true
        } catch {
            message = "Couldn't download “\(track.title)”. Check your connection."
            return false
        }
    }

    /// Fetches the next few songs ahead of the one playing, so the loop never waits, and nothing more: the
    /// playlist stays as large as it is without taking the disk or the app with it.
    func prefetchAhead(_ count: Int = 3) {
        guard backgroundTask == nil else { return }
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            // What comes next: the head of the shuffled round, or the following songs in the list.
            let upcoming = self.shuffle ? Array(self.remaining.prefix(count)) : (1...count).map { (self.index + $0) % self.tracks.count }
            for position in upcoming {
                let track = self.tracks[position]
                if Task.isCancelled { break }
                if self.downloaded.contains(track.id) { continue }
                if await self.ensure(track) == false { break }
            }
            self.backgroundTask = nil
        }
    }

    /// Fetches the whole playlist, in order from here, one song at a time.
    func downloadAll() {
        guard backgroundTask == nil, !allDownloaded else { return }
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            for offset in 0..<self.tracks.count {
                let track = self.tracks[(self.index + offset) % self.tracks.count]
                if Task.isCancelled { break }
                if self.downloaded.contains(track.id) { continue }
                if await self.ensure(track) == false { break }
            }
            self.backgroundTask = nil
        }
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        message = nil
        if let player, !isPlaying, player.url == localURL(for: current) {
            startPlayback(player)
            return
        }
        startTrack(at: index)
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTicker()
    }

    func next() {
        remember(index)
        startTrack(at: nextIndex())
    }

    func previous() {
        // A few seconds in, "previous" restarts the song, as players do.
        if elapsed > 4, let player { player.currentTime = 0; elapsed = 0; if !isPlaying { startPlayback(player) }; return }
        if shuffle {
            // Back to the song played before; going forward again plays the one left behind.
            guard let last = history.popLast() else { return }
            bag.markPlayed(last)
            bag.putBack(index)
            startTrack(at: last)
        } else {
            startTrack(at: (index - 1 + tracks.count) % tracks.count)
        }
    }

    func play(track id: String) {
        guard let position = tracks.firstIndex(where: { $0.id == id }), position != index else { return }
        remember(index)
        // A song picked by hand counts as played this round.
        bag.markPlayed(position)
        startTrack(at: position)
    }

    func setShuffle(_ on: Bool) {
        shuffle = on
        UserDefaults.standard.set(on, forKey: Self.shuffleKey)
        if on { bag.refill(excluding: index) } else { bag.reset([]) }
    }

    private func remember(_ position: Int) {
        history.append(position)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }

    /// The song that comes after this one: the next in the round when shuffled, else the next in the list.
    private func nextIndex() -> Int {
        guard shuffle else { return (index + 1) % tracks.count }
        return bag.next(after: index)
    }

    func seek(to fraction: Double) {
        guard let player, duration > 0 else { return }
        player.currentTime = min(max(fraction, 0), 1) * duration
        elapsed = player.currentTime
    }

    private func startTrack(at position: Int) {
        guard !starting else { return }
        starting = true
        let track = tracks[position]
        index = position
        UserDefaults.standard.set(position, forKey: Self.indexKey)
        elapsed = 0
        duration = Double(track.seconds)
        Task {
            defer { starting = false }
            guard await ensure(track) else { isPlaying = false; return }
            // The person may have moved on while it downloaded.
            guard index == position else { return }
            do {
                let next = try AVAudioPlayer(contentsOf: localURL(for: track))
                next.delegate = self
                next.volume = Float(volume)
                next.prepareToPlay()
                player?.stop()
                player = next
                duration = next.duration
                startPlayback(next)
                // Having one song, get the next few quietly so the loop never waits.
                prefetchAhead()
            } catch {
                // A damaged file: drop it so it is fetched again next time.
                try? FileManager.default.removeItem(at: localURL(for: track))
                downloaded.remove(track.id)
                message = "“\(track.title)” couldn't be played, so it will be downloaded again."
                isPlaying = false
            }
        }
    }

    private func startPlayback(_ player: AVAudioPlayer) {
        player.play()
        isPlaying = true
        startTicker()
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            FeatureMeter.shared.time(.lofi) {
                MainActor.assumeIsolated {
                    guard let self, let player = self.player else { return }
                    self.elapsed = player.currentTime
                }
            }
        }
        ticker?.tolerance = 0.1
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        MainActor.assumeIsolated {
            // On to the next song, and round to the first after the last.
            isPlaying = false
            stopTicker()
            next()
        }
    }

    /// Stops the music and any downloads when the app quits.
    func shutdown() {
        backgroundTask?.cancel()
        player?.stop()
    }
}
