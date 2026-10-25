import AppKit
import FluenceAI
import Foundation
import Observation

/// One GIF from GIPHY.
struct GifItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    /// A small animated version for the picker.
    let previewURL: URL
    /// The version that gets inserted.
    let fullURL: URL
    let width: Int
    let height: Int
    /// The GIPHY page, for copying a link.
    let pageURL: URL?
}

/// GIF search through GIPHY's public API, with the key kept in the Keychain.
@MainActor
@Observable
final class GiphyClient {
    static let shared = GiphyClient()

    static let autocompleteKey = "gifAutocompleteEnabled"
    static let ratingKey = "gifRating"
    private static let account = "giphy-api-key"

    static let ratings: [(value: String, title: String)] = [("g", "G"), ("pg", "PG"), ("pg-13", "PG-13"), ("r", "R")]

    @ObservationIgnored private let secrets: KeychainSecretStore
    /// Bumped when the key changes so views re-check it.
    private(set) var keyRevision = 0

    var autocompleteEnabled: Bool { UserDefaults.standard.bool(forKey: Self.autocompleteKey) }
    var rating: String { UserDefaults.standard.string(forKey: Self.ratingKey) ?? "pg" }

    init() {
        let args = CommandLine.arguments
        let service = args.firstIndex(of: "--keychain-service").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] + ".giphy" : nil }
        secrets = KeychainSecretStore(service: service ?? "com.mcwiseman.FluenceLauncher.giphy")
        if let index = args.firstIndex(of: "--giphy-test-key"), args.indices.contains(index + 1), service != nil {
            try? secrets.setSecret(args[index + 1], for: Self.account)
        }
    }

    var hasKey: Bool { _ = keyRevision; return secrets.hasSecret(for: Self.account) }
    private var key: String? { secrets.secret(for: Self.account) }

    func setKey(_ value: String?) throws {
        try secrets.setSecret(value?.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.account)
        keyRevision += 1
    }

    enum Failure: LocalizedError {
        case noKey, rejected, offline, other
        var errorDescription: String? {
            switch self {
            case .noKey: "Add a GIPHY API key in Settings › GIFs."
            case .rejected: "GIPHY did not accept the API key."
            case .offline: "Couldn't reach GIPHY."
            case .other: "GIPHY returned something unexpected."
            }
        }
    }

    /// Search results, or trending GIFs for an empty query.
    func search(_ query: String, limit: Int = 30, offset: Int = 0) async throws -> [GifItem] {
        guard let key else { throw Failure.noKey }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Test runs can point at a local stand-in server.
        let args = CommandLine.arguments
        let base = args.firstIndex(of: "--giphy-base").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            ?? "https://api.giphy.com/v1/gifs/"
        var components = URLComponents(string: base + (trimmed.isEmpty ? "trending" : "search"))!
        var items = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "limit", value: String(limit)),
                     URLQueryItem(name: "rating", value: rating),
                     URLQueryItem(name: "offset", value: String(offset))]
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "q", value: trimmed)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch { throw Failure.offline }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 { throw Failure.rejected }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else { throw Failure.other }
        return list.compactMap(Self.parse)
    }

    private static func parse(_ entry: [String: Any]) -> GifItem? {
        guard let id = entry["id"] as? String, let images = entry["images"] as? [String: Any] else { return nil }
        func url(_ name: String) -> URL? { ((images[name] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)) }
        func size(_ name: String) -> Int { Int(((images[name] as? [String: Any])?["size"] as? String) ?? "") ?? 0 }
        guard let preview = url("fixed_width_small") ?? url("fixed_width") ?? url("downsized") else { return nil }
        // The original can be large; chat apps refuse big files, so a lighter copy stands in above ~6 MB.
        let full = (size("original") > 6_000_000 ? (url("downsized_medium") ?? url("downsized")) : url("original")) ?? url("downsized") ?? preview
        let still = images["fixed_width_small"] as? [String: Any]
        let width = Int((still?["width"] as? String) ?? "") ?? 200, height = Int((still?["height"] as? String) ?? "") ?? 150
        return GifItem(id: id, title: (entry["title"] as? String) ?? "", previewURL: preview, fullURL: full,
                       width: width, height: height, pageURL: (entry["url"] as? String).flatMap(URL.init(string:)))
    }
}

/// Downloaded GIF previews. Only the compressed bytes are kept, and only up to a small limit: a picture is decoded
/// while its view is on screen and released with it, so closing the picker gives the memory back.
@MainActor
enum GifImageCache {
    private static let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.totalCostLimit = 24_000_000
        cache.countLimit = 80
        return cache
    }()

    static func data(for url: URL) async -> Data? {
        IdleOffloader.shared.touch("gifPreviews")
        if let hit = cache.object(forKey: url as NSURL) { return hit as Data }
        guard let (data, _) = try? await URLSession.shared.data(from: url), data.count > 100 else { return nil }
        cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
        return data
    }

    static func clear() {
        cache.removeAllObjects()
        MemoryRelief.schedule()
    }
}

/// Puts a GIF where the person is typing.
@MainActor
enum GifInsertion {
    /// Downloads the GIF, then pastes it into the app in front (or only copies it when nothing there takes text).
    static func insert(_ item: GifItem, forcePaste: Bool = false, then done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        Task { @MainActor in
            guard item.fullURL.scheme?.lowercased() == "https",
                  let (data, _) = try? await URLSession.shared.data(from: item.fullURL), data.count > 100, data.count <= 40_000_000
            else { done(false); return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceGifs", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The id comes from the network, so only plain characters may become part of the file name.
            let safeID = String(item.id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.prefix(64))
            let file = folder.appendingPathComponent("\(safeID.isEmpty ? UUID().uuidString : safeID).gif")
            guard (try? data.write(to: file)) != nil else { done(false); return }

            let pasteboard = NSPasteboard.general
            let board = NSPasteboardItem()
            board.setData(data, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
            board.setString(file.absoluteString, forType: .fileURL)
            pasteboard.clearContents()
            pasteboard.writeObjects([board])
            let ours = pasteboard.changeCount

            // Autocomplete knows a text field has the cursor (keys were just typed into it), even when the app
            // doesn't report one to Accessibility, so it always pastes.
            if forcePaste || TextInsertion.currentPlan == .paste {
                let source = CGEventSource(stateID: .combinedSessionState)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)
                    event?.flags = .maskCommand
                    event?.post(tap: .cghidEventTap)
                }
            }
            // Tidy the temporary file later; the clipboard keeps the data itself.
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
                if NSPasteboard.general.changeCount != ours { try? FileManager.default.removeItem(at: file) }
            }
            done(true)
        }
    }
}
