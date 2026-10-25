import Foundation
import FluenceTools
import Observation

/// Keeps `Currency` supplied with current exchange rates. One small request (no text of yours is sent), cached on
/// disk and refreshed at most every 12 hours; if it fails the offline table is used.
@MainActor
@Observable
final class LiveRates {
    static let shared = LiveRates()

    static let enabledKey = "textActionsLiveRates"
    private static let cacheKey = "liveRatesCache"
    private static let maxAge: TimeInterval = 6 * 3600
    /// A currency answer on screen refreshes rates older than this.
    private static let useAge: TimeInterval = 30 * 60

    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false
    private(set) var lastFailed = false
    /// When the last request was made, so showing answers can't hammer the server (the rates themselves only change daily).
    private var lastAttempt: Date?

    var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    private struct Cache: Codable { var rates: [String: Double]; var date: String; var fetched: Date; var published: Date? }

    /// Loads the cache right away and refreshes in the background when it is old.
    func start() {
        guard enabled else { Currency.setLive([:], date: ""); return }
        Currency.setUseHandler { Task { @MainActor in LiveRates.shared.refreshIfOlder(Self.useAge) } }
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey), let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            Currency.setLive(cache.rates, date: cache.date, updated: cache.published ?? cache.fetched)
            updatedAt = cache.fetched
            lastAttempt = cache.fetched
        }
        if updatedAt == nil || Date().timeIntervalSince(updatedAt!) > Self.maxAge { refresh() }
    }

    func refreshIfOlder(_ age: TimeInterval) {
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < age { return }
        refresh()
    }

    func refresh() {
        guard enabled, !isRefreshing, let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return }
        isRefreshing = true
        lastAttempt = Date()
        Task {
            defer { isRefreshing = false }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (root["result"] as? String) == "success",
                  response.url?.scheme == "https",
                  let raw = root["rates"] as? [String: Any] else { lastFailed = true; Currency.setRefreshFailed(true); return }
            var rates: [String: Double] = [:]
            for (code, value) in raw { if let number = value as? Double, number > 0 { rates[code] = number } }
            guard rates["USD"] != nil, rates.count > 20 else { lastFailed = true; Currency.setRefreshFailed(true); return }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = TimeZone(identifier: "UTC")
            let date = formatter.string(from: Date())
            let published = (root["time_last_update_unix"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
            Currency.setLive(rates, date: date, updated: published)
            Currency.setRefreshFailed(false)
            updatedAt = published
            lastFailed = false
            let cache = Cache(rates: rates, date: date, fetched: Date(), published: published)
            if let encoded = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(encoded, forKey: Self.cacheKey) }
        }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { Currency.setLive([:], date: "") }
    }
}
