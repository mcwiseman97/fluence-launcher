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
    private static let maxAge: TimeInterval = 12 * 3600

    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false
    private(set) var lastFailed = false

    var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    private struct Cache: Codable { var rates: [String: Double]; var date: String; var fetched: Date }

    /// Loads the cache right away and refreshes in the background when it is old.
    func start() {
        guard enabled else { Currency.setLive([:], date: ""); return }
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey), let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            Currency.setLive(cache.rates, date: cache.date)
            updatedAt = cache.fetched
        }
        if updatedAt == nil || Date().timeIntervalSince(updatedAt!) > Self.maxAge { refresh() }
    }

    func refresh() {
        guard enabled, !isRefreshing, let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return }
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (root["result"] as? String) == "success",
                  let raw = root["rates"] as? [String: Any] else { lastFailed = true; return }
            var rates: [String: Double] = [:]
            for (code, value) in raw { if let number = value as? Double, number > 0 { rates[code] = number } }
            guard rates["USD"] != nil, rates.count > 20 else { lastFailed = true; return }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = TimeZone(identifier: "UTC")
            let date = formatter.string(from: Date())
            Currency.setLive(rates, date: date)
            updatedAt = Date()
            lastFailed = false
            let cache = Cache(rates: rates, date: date, fetched: Date())
            if let encoded = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(encoded, forKey: Self.cacheKey) }
        }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { Currency.setLive([:], date: "") }
    }
}
