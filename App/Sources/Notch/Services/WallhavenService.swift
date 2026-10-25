import AppKit
import FluenceAI
import Foundation
import Observation

/// What Settings → Fluence Notch → Wallhaven keeps. Plain values live in UserDefaults; the API key lives in the
/// Keychain (see `WallhavenService.secrets`).
enum WallhavenSettings {
    static let tagsKey = "wallhavenDefaultTags"
    static let minResolutionKey = "wallhavenMinResolution"
    static let sketchyKey = "wallhavenIncludeSketchy"
    static let nsfwKey = "wallhavenIncludeNSFW"
    static let sortingKey = "wallhavenSorting"
    static let cacheLimitKey = "wallhavenCacheLimitMB"
    static let keepOriginalsKey = "wallhavenKeepOriginals"

    /// Resolution floors offered in Settings. "" means no minimum.
    static let resolutions: [(value: String, title: String)] = [
        ("", String(localized: "Any size")), ("1920x1080", "1920 × 1080"), ("2560x1440", "2560 × 1440"),
        ("3440x1440", "3440 × 1440"), ("3840x2160", "3840 × 2160 (4K)"), ("5120x2880", "5120 × 2880 (5K)"),
    ]
}

enum WallhavenSorting: String, CaseIterable, Identifiable {
    case toplist, relevance, date_added, random, views, favorites
    var id: String { rawValue }
    var title: String {
        switch self {
        case .toplist: String(localized: "Top")
        case .relevance: String(localized: "Relevance")
        case .date_added: String(localized: "Latest")
        case .random: String(localized: "Random")
        case .views: String(localized: "Most viewed")
        case .favorites: String(localized: "Most favorited")
        }
    }
}

struct WallhavenWallpaper: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let pageURL: URL
    let fullURL: URL
    let thumbURL: URL
    let resolution: String
    let purity: String
    let fileSize: Int
    let colors: [String]
}

enum WallhavenError: LocalizedError {
    case keyRejected, rateLimited, offline(String), badResponse, tooLarge, unsafeSource, notAnImage, noScreens, saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .keyRejected: String(localized: "Wallhaven rejected the API key. Check it in Settings → Fluence Notch → Wallhaven.")
        case .rateLimited: String(localized: "Wallhaven is rate limiting requests. Wait a minute and try again.")
        case .offline(let detail): String(localized: "Couldn't reach Wallhaven. \(detail)")
        case .badResponse: String(localized: "Wallhaven sent something unexpected.")
        case .tooLarge: String(localized: "That wallpaper is larger than the download limit.")
        case .unsafeSource: String(localized: "The wallpaper's address isn't one Wallhaven serves from, so it was not downloaded.")
        case .notAnImage: String(localized: "The download wasn't an image.")
        case .noScreens: String(localized: "There is no display to set a wallpaper on.")
        case .saveFailed(let detail): String(localized: "Couldn't save to Pictures/Wallhaven. \(detail)")
        }
    }
}

/// Searches Wallhaven's public API and sets wallpapers. The key is sent only to wallhaven.cc, in a header (never in
/// a URL), and is never logged.
@MainActor
@Observable
final class WallhavenService {
    static let shared = WallhavenService()
    static let account = "wallhaven-api-key"
    static let maxDownload = 120 * 1024 * 1024

    private(set) var results: [WallhavenWallpaper] = []
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var hasMore = false
    private(set) var keyRevision = 0
    private(set) var applyingID: String?
    private(set) var appliedID: String?
    private(set) var cacheBytes: Int64 = 0
    /// Wallpapers the person hearted, newest first. Kept in Application Support.
    private(set) var favorites: [WallhavenWallpaper] = []
    /// Ids already in ~/Pictures/Wallhaven.
    private(set) var savedIDs: Set<String> = []
    private(set) var savingID: String?
    private(set) var notice: String?

    @ObservationIgnored private var page = 1
    @ObservationIgnored private var seed: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastQuery = Query()
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private let session: URLSession

    struct Query: Equatable {
        var text = ""
        var sorting = WallhavenSorting.toplist
        var sketchy = false
        var nsfw = false
    }

    init() {
        // A test copy can use its own Keychain service so it never touches real keys.
        let args = CommandLine.arguments
        let override = args.firstIndex(of: "--keychain-service").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] + ".wallhaven" : nil }
        secrets = KeychainSecretStore(service: override ?? "com.mcwiseman.FluenceLauncher.wallhaven")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": "FluenceLauncher/1.0"]
        session = URLSession(configuration: configuration)
        favorites = Self.loadFavorites()
        refreshSaved()
    }

    // MARK: Key

    var hasKey: Bool { _ = keyRevision; return secrets.hasSecret(for: Self.account) }

    func setKey(_ key: String?) throws {
        try secrets.setSecret(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.account)
        keyRevision += 1
        if !hasKey {
            // Without a key only SFW is allowed, so the switches go back off.
            UserDefaults.standard.set(false, forKey: WallhavenSettings.sketchyKey)
            UserDefaults.standard.set(false, forKey: WallhavenSettings.nsfwKey)
        }
    }

    /// Asks Wallhaven whether a key is accepted, by reading the account's settings. Returns nil when it is.
    func validate(_ candidate: String? = nil) async -> String? {
        let key = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? secrets.secret(for: Self.account)
        guard let key, !key.isEmpty else { return String(localized: "Enter a key first.") }
        guard let url = URL(string: "https://wallhaven.cc/api/v1/settings") else { return WallhavenError.badResponse.localizedDescription }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return WallhavenError.badResponse.localizedDescription }
            switch http.statusCode {
            case 200:
                return (try? JSONSerialization.jsonObject(with: data)) is [String: Any] ? nil : WallhavenError.badResponse.localizedDescription
            case 401: return WallhavenError.keyRejected.localizedDescription
            case 429: return WallhavenError.rateLimited.localizedDescription
            default: return String(localized: "Wallhaven answered with status \(http.statusCode).")
            }
        } catch {
            return WallhavenError.offline((error as NSError).localizedDescription).localizedDescription
        }
    }

    // MARK: Search

    /// A fresh search. Sketchy and NSFW results are only requested when a key is saved.
    func search(_ query: Query) {
        generation += 1
        lastQuery = query
        page = 1
        seed = nil
        results = []
        hasMore = false
        problem = nil
        load(append: false)
    }

    func loadMore() {
        guard hasMore, !loading else { return }
        page += 1
        load(append: true)
    }

    private func load(append: Bool) {
        let token = generation
        let query = lastQuery
        let defaults = UserDefaults.standard
        let tags = defaults.string(forKey: WallhavenSettings.tagsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let minimum = defaults.string(forKey: WallhavenSettings.minResolutionKey) ?? ""
        let key = secrets.secret(for: Self.account).flatMap { $0.isEmpty ? nil : $0 }
        var items = [URLQueryItem]()
        let text = [tags, query.text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        if !text.isEmpty { items.append(URLQueryItem(name: "q", value: String(text.prefix(200)))) }
        items.append(URLQueryItem(name: "categories", value: "111"))
        // SFW only, unless a key is set and the person opted in. Wallhaven itself needs a key for NSFW as well.
        let sketchy = key != nil && query.sketchy ? "1" : "0"
        let nsfw = key != nil && query.nsfw ? "1" : "0"
        items.append(URLQueryItem(name: "purity", value: "1" + sketchy + nsfw))
        items.append(URLQueryItem(name: "sorting", value: query.sorting.rawValue))
        items.append(URLQueryItem(name: "order", value: "desc"))
        if query.sorting == .toplist { items.append(URLQueryItem(name: "topRange", value: "1M")) }
        if minimum.range(of: #"^\d{3,5}x\d{3,5}$"#, options: .regularExpression) != nil {
            items.append(URLQueryItem(name: "atleast", value: minimum))
        }
        items.append(URLQueryItem(name: "page", value: String(page)))
        if let seed, query.sorting == .random { items.append(URLQueryItem(name: "seed", value: seed)) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "wallhaven.cc"
        components.path = "/api/v1/search"
        components.queryItems = items
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        if let key { request.setValue(key, forHTTPHeaderField: "X-API-Key") }
        loading = true
        Task {
            defer { if token == generation { loading = false } }
            do {
                let (data, response) = try await session.data(for: request)
                guard token == generation else { return }
                guard let http = response as? HTTPURLResponse else { throw WallhavenError.badResponse }
                switch http.statusCode {
                case 200: break
                case 401: throw WallhavenError.keyRejected
                case 429: throw WallhavenError.rateLimited
                default: throw WallhavenError.offline(String(localized: "Status \(http.statusCode)."))
                }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let list = json["data"] as? [[String: Any]] else { throw WallhavenError.badResponse }
                let parsed = list.compactMap(Self.parse)
                let known = Set(results.map(\.id))
                results += parsed.filter { !known.contains($0.id) }
                let meta = json["meta"] as? [String: Any]
                let current = meta?["current_page"] as? Int ?? page
                let last = meta?["last_page"] as? Int ?? current
                seed = meta?["seed"] as? String
                hasMore = current < last
                problem = results.isEmpty ? String(localized: "No wallpapers matched.") : nil
            } catch let error as WallhavenError {
                if token == generation { problem = error.localizedDescription }
            } catch is CancellationError {
            } catch {
                if token == generation { problem = WallhavenError.offline((error as NSError).localizedDescription).localizedDescription }
            }
        }
    }

    private nonisolated static func parse(_ item: [String: Any]) -> WallhavenWallpaper? {
        guard let id = item["id"] as? String, id.range(of: #"^[A-Za-z0-9]{1,16}$"#, options: .regularExpression) != nil,
              let path = item["path"] as? String, let full = URL(string: path), isWallhavenHost(full),
              let thumbs = item["thumbs"] as? [String: Any], let small = thumbs["large"] as? String ?? thumbs["small"] as? String,
              let thumb = URL(string: small), isWallhavenHost(thumb),
              let page = (item["url"] as? String).flatMap(URL.init(string:)), isWallhavenHost(page)
        else { return nil }
        return WallhavenWallpaper(id: id, pageURL: page, fullURL: full, thumbURL: thumb, resolution: item["resolution"] as? String ?? "",
                                  purity: item["purity"] as? String ?? "sfw", fileSize: item["file_size"] as? Int ?? 0,
                                  colors: item["colors"] as? [String] ?? [])
    }

    /// Only Wallhaven's own hosts, over https, are fetched.
    nonisolated static func isWallhavenHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return host == "wallhaven.cc" || host.hasSuffix(".wallhaven.cc")
    }

    // MARK: Setting a wallpaper

    private static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Fluence Launcher/Wallhaven", isDirectory: true)
    }

    /// Downloads the full-resolution file in the background, then applies it to every display.
    func setWallpaper(_ wallpaper: WallhavenWallpaper) {
        guard applyingID == nil else { return }
        applyingID = wallpaper.id
        problem = nil
        notice = nil
        Task {
            defer { applyingID = nil }
            do {
                let file = try await download(wallpaper)
                guard !NSScreen.screens.isEmpty else { throw WallhavenError.noScreens }
                for screen in NSScreen.screens {
                    try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: [:])
                }
                appliedID = wallpaper.id
                trimCache(keeping: file)
                do { try exportToLibrary(file, id: wallpaper.id) } catch { problem = error.localizedDescription }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func download(_ wallpaper: WallhavenWallpaper) async throws -> URL {
        guard Self.isWallhavenHost(wallpaper.fullURL) else { throw WallhavenError.unsafeSource }
        let folder = Self.cacheFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = wallpaper.fullURL.pathExtension.lowercased()
        let name = "wallhaven-\(wallpaper.id).\(["jpg", "jpeg", "png"].contains(ext) ? ext : "jpg")"
        let destination = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            return destination
        }
        // A key is sent as well so a file the account is allowed to see (sketchy or NSFW) downloads.
        var request = URLRequest(url: wallpaper.fullURL)
        if wallpaper.purity != "sfw", let key = secrets.secret(for: Self.account), !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "X-API-Key")
        }
        request.timeoutInterval = 120
        let (temporary, response): (URL, URLResponse)
        do { (temporary, response) = try await session.download(for: request) } catch {
            throw WallhavenError.offline((error as NSError).localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw (response as? HTTPURLResponse)?.statusCode == 401 ? WallhavenError.keyRejected : WallhavenError.badResponse
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int) ?? 0
        guard size > 0, size <= Self.maxDownload else { throw WallhavenError.tooLarge }
        guard NSImage(contentsOf: temporary) != nil else { throw WallhavenError.notAnImage }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    // MARK: Favorites

    private static var favoritesFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Fluence Launcher/wallhaven-favorites.json")
    }

    private static func loadFavorites() -> [WallhavenWallpaper] {
        guard let data = try? Data(contentsOf: favoritesFile), data.count < 8_000_000,
              let list = try? JSONDecoder().decode([WallhavenWallpaper].self, from: data) else { return [] }
        // The file is plain JSON on disk, so every entry is checked again before it can be fetched.
        var seen = Set<String>()
        return list.filter {
            $0.id.range(of: #"^[A-Za-z0-9]{1,16}$"#, options: .regularExpression) != nil
                && isWallhavenHost($0.fullURL) && isWallhavenHost($0.thumbURL) && isWallhavenHost($0.pageURL)
                && seen.insert($0.id).inserted
        }
    }

    func isFavorite(_ wallpaper: WallhavenWallpaper) -> Bool { favorites.contains { $0.id == wallpaper.id } }

    func toggleFavorite(_ wallpaper: WallhavenWallpaper) {
        if let index = favorites.firstIndex(where: { $0.id == wallpaper.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(wallpaper, at: 0)
        }
        persistFavorites()
    }

    private func persistFavorites() {
        let snapshot = favorites
        let file = Self.favoritesFile
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
            } catch {}
        }
    }

    // MARK: Pictures/Wallhaven

    nonisolated static var libraryFolder: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Wallhaven", isDirectory: true)
    }

    func isSaved(_ wallpaper: WallhavenWallpaper) -> Bool { savedIDs.contains(wallpaper.id) }

    func refreshSaved() {
        Task.detached(priority: .utility) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.libraryFolder.path)) ?? []
            let ids = Set(names.compactMap { name -> String? in
                guard name.hasPrefix("wallhaven-"), let dot = name.lastIndex(of: ".") else { return nil }
                let id = String(name[name.index(name.startIndex, offsetBy: 10)..<dot])
                return id.range(of: #"^[A-Za-z0-9]{1,16}$"#, options: .regularExpression) != nil ? id : nil
            })
            await WallhavenService.shared.setSavedIDs(ids)
        }
    }

    private func setSavedIDs(_ ids: Set<String>) { savedIDs = ids }

    /// The explicit Download action: fetches the full file (or reuses the cached one) and keeps a copy in Pictures.
    func download(toLibrary wallpaper: WallhavenWallpaper) {
        guard savingID == nil, applyingID == nil else { return }
        if isSaved(wallpaper) { notice = String(localized: "Already in Pictures/Wallhaven."); return }
        savingID = wallpaper.id
        problem = nil
        notice = nil
        Task {
            defer { savingID = nil }
            do {
                let file = try await download(wallpaper)
                try exportToLibrary(file, id: wallpaper.id)
                notice = String(localized: "Saved to Pictures/Wallhaven.")
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// Copies a cached file into ~/Pictures/Wallhaven. A file that is already there is left alone. The copy is made
    /// under a temporary name and renamed into place, so a half-written file never carries the final name.
    private func exportToLibrary(_ source: URL, id: String) throws {
        guard id.range(of: #"^[A-Za-z0-9]{1,16}$"#, options: .regularExpression) != nil else { throw WallhavenError.unsafeSource }
        let ext = source.pathExtension.lowercased()
        let name = "wallhaven-\(id).\(["jpg", "jpeg", "png"].contains(ext) ? ext : "jpg")"
        let fm = FileManager.default
        let folder = Self.libraryFolder
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(name)
            guard destination.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { throw WallhavenError.unsafeSource }
            if fm.fileExists(atPath: destination.path) { savedIDs.insert(id); return }
            let partial = folder.appendingPathComponent(".\(name).\(UUID().uuidString).partial")
            do {
                try fm.copyItem(at: source, to: partial)
                try fm.moveItem(at: partial, to: destination)
            } catch {
                try? fm.removeItem(at: partial)
                throw error
            }
            savedIDs.insert(id)
        } catch let error as WallhavenError {
            throw error
        } catch {
            throw WallhavenError.saveFailed((error as NSError).localizedDescription)
        }
    }

    // MARK: Cache

    /// Wallpapers stay on disk while they are the desktop picture, so the system keeps showing them. Older ones go
    /// first when the folder grows past the limit chosen in Settings.
    func trimCache(keeping current: URL? = nil) {
        let limitMB = UserDefaults.standard.object(forKey: WallhavenSettings.cacheLimitKey) as? Int ?? 500
        let limit = Int64(max(limitMB, 50)) * 1024 * 1024
        let folder = Self.cacheFolder
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
            var entries = files.compactMap { url -> (URL, Date, Int64)? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
                return (url, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
            }.sorted { $0.1 > $1.1 }
            var total: Int64 = 0
            for entry in entries {
                total += entry.2
                if total > limit, entry.0 != current { try? fm.removeItem(at: entry.0); total -= entry.2 }
            }
            entries.removeAll()
            await WallhavenService.shared.setCacheBytes(total)
        }
    }

    private func setCacheBytes(_ value: Int64) { cacheBytes = value }

    func refreshCacheSize() {
        let folder = Self.cacheFolder
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let total = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            await WallhavenService.shared.setCacheBytes(total)
        }
    }

    /// Deletes every downloaded wallpaper except the one the desktop is showing now.
    func clearCache() {
        let folder = Self.cacheFolder
        let inUse = Set(NSScreen.screens.compactMap { NSWorkspace.shared.desktopImageURL(for: $0)?.standardizedFileURL })
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where !inUse.contains(file.standardizedFileURL) {
                try? fm.removeItem(at: file)
            }
            await WallhavenService.shared.refreshCacheSize()
        }
    }
}

// MARK: - Thumbnails

/// Small pictures are fetched once and kept in memory while the page is in use.
@MainActor
final class WallhavenThumbnails {
    static let shared = WallhavenThumbnails()
    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession

    init() {
        cache.countLimit = 160
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    func image(for url: URL) async -> NSImage? {
        guard WallhavenService.isWallhavenHost(url) else { return nil }
        IdleOffloader.shared.touch("wallhavenImages")
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 4_000_000, let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    func clear() { cache.removeAllObjects() }
}
