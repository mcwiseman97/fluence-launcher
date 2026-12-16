import Foundation
import Observation

public struct FileHit: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let lastUsed: Date?

    /// The path is the identity, so a file keeps its row as results update.
    public var id: String { url.path }

    public init(url: URL, name: String, isDirectory: Bool, lastUsed: Date?) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.lastUsed = lastUsed
    }
}

public enum FileRanker {
    /// Places that match often but are never what someone is looking for.
    static let excludedFragments = ["/.Trash/", ".app/", "/node_modules/", "/.git/", "/.build/", "/DerivedData/", "/.npm/", "/.cache/"]

    /// `allowedRoots` are folders the user chose on purpose (iCloud Drive lives
    /// inside ~/Library), so the "~/Library is noise" rule does not apply inside them.
    public static func isExcluded(_ path: String, home: String = NSHomeDirectory(), allowedRoots: [String] = []) -> Bool {
        let allowed = allowedRoots.contains { SearchScope.contains(folder: $0, path: path) }
        if path.hasPrefix(home + "/Library/"), !allowed { return true }
        return excludedFragments.contains { path.contains($0) }
    }

    /// Best name match first (exact, prefix, word prefix, substring), then the
    /// most recently used, then folders before files, then path for a stable order.
    public static func rank(_ hits: [FileHit], query: String, limit: Int) -> [FileHit] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { SearchQuery(String($0)) }
        let phraseQuery = SearchQuery(query)
        var scored: [(hit: FileHit, score: Int)] = []
        scored.reserveCapacity(hits.count)
        for hit in hits {
            // Multi-word queries match each word separately (the weakest word
            // counts), but matching the whole phrase, as in "Fluence Launcher"
            // for a file of that name, is better than either.
            let key = SearchKey(hit.name)
            var score = Int.max
            for token in tokens {
                score = min(score, AppMatcher.match(token, key)?.score ?? 100)
            }
            if tokens.count > 1, let phrase = AppMatcher.match(phraseQuery, key)?.score {
                score = max(score, phrase)
            }
            scored.append((hit, tokens.isEmpty ? 0 : score))
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let a = $0.hit.lastUsed ?? .distantPast, b = $1.hit.lastUsed ?? .distantPast
            if a != b { return a > b }
            if $0.hit.isDirectory != $1.hit.isDirectory { return $0.hit.isDirectory }
            if $0.hit.name.count != $1.hit.name.count { return $0.hit.name.count < $1.hit.name.count }
            return $0.hit.url.path < $1.hit.url.path
        }
        return scored.prefix(limit).map(\.hit)
    }
}

/// Searches file and folder names with Spotlight. Each new query waits a
/// moment for typing to settle, and the previous results stay on screen until
/// the new ones arrive, so the list never blanks between keystrokes.
@MainActor
@Observable
public final class FileSearcher {
    public private(set) var results: [FileHit] = []
    public private(set) var isSearching = false

    @ObservationIgnored private let scopes: [Any]
    /// The folders to search and skip. When set it replaces the fixed `scopes`.
    @ObservationIgnored public var scopeProvider: (@MainActor () -> SearchScope)?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let resultLimit: Int
    @ObservationIgnored private let gatherLimit: Int
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var activeScope: SearchScope?

    public init(
        scopes: [Any] = [NSMetadataQueryUserHomeScope],
        debounce: Duration = .milliseconds(150),
        resultLimit: Int = 40,
        gatherLimit: Int = 3000
    ) {
        self.scopes = scopes
        self.debounce = debounce
        self.resultLimit = resultLimit
        self.gatherLimit = gatherLimit
    }

    public static let minimumQueryLength = 2

    public func search(_ text: String) {
        task?.cancel()
        stopQuery()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= Self.minimumQueryLength else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        task = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.start(text)
        }
    }

    public func cancel() {
        task?.cancel()
        stopQuery()
        isSearching = false
    }

    private func start(_ text: String) {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let query = NSMetadataQuery()
        activeScope = scopeProvider?()
        if let activeScope {
            query.searchScopes = activeScope.searchedFolders.filter { FileManager.default.fileExists(atPath: $0) }
        } else {
            query.searchScopes = scopes
        }
        let predicates = tokens.map { NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemDisplayNameKey, $0) }
        // NSMetadataQuery throws for a compound predicate with a single part.
        query.predicate = predicates.count == 1 ? predicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(text) }
        }
        self.query = query
        query.start()
    }

    private func finish(_ text: String) {
        guard let query else { return }
        query.disableUpdates()
        let roots = activeScope?.searchedFolders ?? []
        var hits: [FileHit] = []
        for index in 0..<min(query.resultCount, gatherLimit) {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !FileRanker.isExcluded(path, allowedRoots: roots.filter { $0 != SearchScope.homePath }),
                  activeScope?.isExcluded(path) != true
            else { continue }
            let types = item.value(forAttribute: NSMetadataItemContentTypeTreeKey) as? [String] ?? []
            hits.append(FileHit(
                url: URL(filePath: path),
                name: item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String ?? (path as NSString).lastPathComponent,
                isDirectory: types.contains("public.folder"),
                lastUsed: item.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date
            ))
        }
        stopQuery()
        let ranked = FileRanker.rank(hits, query: text, limit: resultLimit)
        if ranked != results { results = ranked }
        isSearching = false
    }

    private func stopQuery() {
        query?.stop()
        query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

