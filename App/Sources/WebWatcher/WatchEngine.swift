import AppKit
import FluenceAI
import Observation

/// Header values for watches that need one (a token for a private page) live here, in the Keychain.
enum WatchSecrets {
    static let store: SecretStore = ProcessInfo.processInfo.environment["FLUENCE_TOOLS_DIR"] != nil
        ? MemorySecretStore() : KeychainSecretStore(service: "com.mcwiseman.FluenceLauncher.webwatcher")
    static func get(_ id: UUID) -> String? { store.secret(for: id.uuidString) }
    static func set(_ value: String?, for id: UUID) { try? store.setSecret(value, for: id.uuidString) }
    static func has(_ id: UUID) -> Bool { store.hasSecret(for: id.uuidString) }
}

struct WatchProbe: Sendable {
    var text: String
    var matches: Int
    var title: String?
    var statusCode: Int
    var durationMs: Int
    var finalURL: String
}

/// Runs each enabled watch on its schedule while Fluence is running, compares what it finds with the last reading, and
/// raises a Fluence notification when the user's condition is met.
@MainActor
@Observable
final class WatchEngine {
    static let shared = WatchEngine()
    static let backgroundKey = "webWatcherBackground"

    private(set) var watches: [Watch] = []
    private(set) var checking: Set<UUID> = []
    var unreadCount: Int { watches.filter(\.unread).count }

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    static let maxVersions = 15
    static let maxStoredText = 40_000

    var backgroundEnabled: Bool { UserDefaults.standard.object(forKey: Self.backgroundKey) as? Bool ?? true }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        watches = ToolStorage.load([Watch].self, tool: "WebWatcher", file: "watches.json") ?? []
    }

    // MARK: Scheduling

    func start() {
        loadIfNeeded()
        loop?.cancel()
        guard backgroundEnabled else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            while !Task.isCancelled {
                guard let self else { return }
                self.runDue()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil; saveNow() }

    func nextCheck(for watch: Watch) -> Date? {
        guard watch.enabled else { return nil }
        guard let last = watch.lastCheck else { return .distantPast }
        var delay = Double(watch.effectiveInterval) * 60
        if watch.consecutiveFailures > 0 && watch.condition != .down {
            delay = min(max(delay, 300) * pow(2, Double(min(watch.consecutiveFailures, 4))), 6 * 3600)
        }
        return last.addingTimeInterval(delay)
    }

    private func runDue() {
        let now = Date()
        var slots = max(0, 2 - running)
        for watch in watches where watch.enabled && !checking.contains(watch.id) {
            guard slots > 0, let due = nextCheck(for: watch), due <= now else { continue }
            slots -= 1
            Task { await check(watch.id) }
        }
    }

    func checkAll() async {
        for watch in watches where watch.enabled { await check(watch.id) }
    }

    // MARK: Checking

    /// Reads the page once for the given settings without saving anything (the editor's Test button).
    static func probe(_ watch: Watch) async throws -> WatchProbe {
        let url: URL
        switch WebFetcher.validate(watch.url) {
        case .success(let u): url = u
        case .failure(let f): throw f
        }
        let secret = WatchSecrets.get(watch.id)
        let header = watch.headerName.isEmpty || secret == nil ? nil : (watch.headerName, secret!)
        let selector = watch.target == .element ? watch.selector : nil
        if watch.target == .element { _ = try HTMLQuery.xpath(for: watch.selector) }
        let started = Date()
        if watch.renderScripts {
            let html = try await PageRenderer.render(url, header: header)
            let extraction = try HTMLQuery.extract(text: html, selector: selector)
            return WatchProbe(text: extraction.text, matches: extraction.matches, title: extraction.title, statusCode: 200,
                              durationMs: Int(Date().timeIntervalSince(started) * 1000), finalURL: url.absoluteString)
        }
        let result = try await WebFetcher.fetch(url, header: header)
        let extraction = try HTMLQuery.extract(text: WebFetcher.decode(result.data, contentType: result.contentType), selector: selector, contentType: result.contentType)
        return WatchProbe(text: extraction.text, matches: extraction.matches, title: extraction.title, statusCode: result.statusCode,
                          durationMs: result.durationMs, finalURL: result.finalURL.absoluteString)
    }

    func check(_ id: UUID) async {
        guard let index = watches.firstIndex(where: { $0.id == id }), !checking.contains(id) else { return }
        checking.insert(id); running += 1
        defer { checking.remove(id); running = max(0, running - 1) }
        let snapshot = watches[index]
        do {
            let probe = try await Self.probe(snapshot)
            guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
            apply(probe, at: i)
        } catch {
            guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
            applyFailure(error, at: i)
        }
        scheduleSave()
    }

    private func apply(_ probe: WatchProbe, at i: Int) {
        var watch = watches[i]
        let wasDown = watch.isDown
        let text = WatchEvaluator.normalized(probe.text, ignore: watch.ignorePattern)
        watch.lastCheck = Date(); watch.lastStatusCode = probe.statusCode; watch.lastDurationMs = probe.durationMs
        watch.health = .ok; watch.lastError = nil; watch.consecutiveFailures = 0; watch.isDown = false
        watch.currentMatches = probe.matches
        if watch.target == .element && probe.matches == 0 {
            watch.lastError = "The selector matched nothing on the page. The page may have changed, or it builds itself in the browser (try “Run page scripts”)."
            watch.health = .failing
            watches[i] = watch
            return
        }
        let previous: String? = watch.versions.isEmpty ? nil : watch.current
        let outcome = WatchEvaluator.evaluate(watch, old: previous, new: text)
        if previous == nil {
            watch.versions.insert(WatchVersion(date: Date(), text: String(text.prefix(Self.maxStoredText)), summary: "First reading"), at: 0)
        } else if outcome.changed {
            watch.lastChange = Date()
            watch.latestSummary = outcome.summary
            watch.unread = true
            watch.versions.insert(WatchVersion(date: Date(), text: String(text.prefix(Self.maxStoredText)), summary: outcome.summary), at: 0)
            if watch.versions.count > Self.maxVersions { watch.versions.removeLast(watch.versions.count - Self.maxVersions) }
        }
        watch.current = text
        if watch.condition == .down, wasDown {
            notify(watch, title: "\(watch.displayName) is back up", body: "It answered normally in \(probe.durationMs) ms.", symbol: "checkmark.circle")
        } else if let alert = outcome.alert, watch.condition != .down {
            notify(watch, title: watch.displayName, body: alert, symbol: "eye")
        }
        watches[i] = watch
    }

    private func applyFailure(_ error: Error, at i: Int) {
        var watch = watches[i]
        let wasDown = watch.isDown
        watch.lastCheck = Date()
        watch.health = .failing
        watch.consecutiveFailures += 1
        watch.lastError = error.localizedDescription
        watch.lastStatusCode = (error as? FetchFailure)?.statusCode
        // A selector or address mistake is the user's to fix, not an outage.
        let outage = error is FetchFailure || error is URLError
        if watch.condition == .down, outage, watch.consecutiveFailures >= 2, !wasDown {
            watch.isDown = true
            watch.lastChange = Date(); watch.unread = true; watch.latestSummary = "Down: " + error.localizedDescription
            notify(watch, title: "\(watch.displayName) is down", body: error.localizedDescription, symbol: "exclamationmark.triangle")
        } else if wasDown {
            watch.isDown = true
        }
        watches[i] = watch
    }

    private func notify(_ watch: Watch, title: String, body: String, symbol: String) {
        NotificationHub.shared.post(app: "Web Watcher", title: title, body: body, symbol: symbol)
    }

    // MARK: Editing

    func add(_ watch: Watch, headerValue: String?) {
        loadIfNeeded()
        var new = watch
        new.createdAt = Date()
        watches.insert(new, at: 0)
        if let headerValue, !headerValue.isEmpty { WatchSecrets.set(headerValue, for: new.id) }
        scheduleSave()
        Task { await check(new.id) }
    }

    func update(_ watch: Watch, headerValue: String?) {
        guard let i = watches.firstIndex(where: { $0.id == watch.id }) else { return }
        var updated = watch
        let old = watches[i]
        // Changing what is watched starts a new baseline so the old text isn't compared with something else.
        let moved = old.url != watch.url || old.selector != watch.selector || old.target != watch.target || old.renderScripts != watch.renderScripts || old.ignorePattern != watch.ignorePattern
        if moved { updated.current = ""; updated.versions = []; updated.lastChange = nil; updated.unread = false; updated.latestSummary = ""; updated.isDown = false; updated.consecutiveFailures = 0 }
        watches[i] = updated
        if let headerValue { WatchSecrets.set(headerValue.isEmpty ? nil : headerValue, for: watch.id) }
        if updated.headerName.isEmpty { WatchSecrets.set(nil, for: watch.id) }
        scheduleSave()
        if moved { Task { await check(watch.id) } }
    }

    func remove(_ id: UUID) {
        watches.removeAll { $0.id == id }
        WatchSecrets.set(nil, for: id)
        scheduleSave()
    }

    func markRead(_ id: UUID) {
        guard let i = watches.firstIndex(where: { $0.id == id }), watches[i].unread else { return }
        watches[i].unread = false
        scheduleSave()
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
        watches[i].enabled = enabled
        scheduleSave()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        guard loaded else { return }
        ToolStorage.save(watches, tool: "WebWatcher", file: "watches.json")
    }
}
