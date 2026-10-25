import Foundation
import Observation

// MARK: - Data

enum WDRefKind: String, Codable, Sendable, CaseIterable {
    case html, css, js, api, other
    var label: String {
        switch self { case .html: "HTML"; case .css: "CSS"; case .js: "JavaScript"; case .api: "Web API"; case .other: "Platform" }
    }
}

enum WDRefBaseline: Sendable { case widely, newly, limited
    var label: String {
        switch self { case .widely: "Widely available"; case .newly: "Newly available"; case .limited: "Limited availability" }
    }
}

struct WDRefExample: Codable, Sendable, Hashable {
    var title: String
    var lang: String
    var code: String
}

/// One feature from the web-features dataset (the data MDN's Baseline badges come from).
struct WDRefFeature: Codable, Sendable, Hashable {
    var id: String
    var name: String
    var d: String
    var k: String
    var b: String
    var s: [String: String]
    var lo: String?
    var hi: String?
    var sp: String?
    var m: String?
    var g: [String]?
    var x: Discouraged?
    struct Discouraged: Codable, Sendable, Hashable { var reason: String; var alt: [String] }
}

struct WDRefCurated: Codable, Sendable, Hashable {
    var id: String
    var type: String
    var title: String
    var kind: String
    var tags: [String]
    var summary: String
    var wf: [String]
    var mdn: String?
    var examples: [WDRefExample]?
    var note: String?
    var outdated: String?
    var modern: String?
    var lang: String?
}

struct WDRefFile: Codable, Sendable { var version: String; var generated: String; var features: [WDRefFeature] }
struct WDRefCuratedFile: Codable, Sendable { var entries: [WDRefCurated] }

/// What the list and detail pages show: a curated entry merged with its Baseline data, or a plain feature.
struct WDRefItem: Identifiable, Sendable, Hashable {
    enum Source: Sendable { case curated, pattern, feature }
    var id: String
    var source: Source
    var title: String
    var kind: WDRefKind
    var summary: String
    var tags: [String]
    var baseline: WDRefBaseline?
    var since: String?               // yyyy-mm-dd
    var support: [(browser: String, version: String)]
    var mdnPath: String?
    var spec: String?
    var examples: [WDRefExample]
    var note: String?
    var outdated: String?
    var modern: String?
    var lang: String
    var deprecated: String?
    var alternatives: [String]       // item ids
    var featureIDs: [String]
    var searchKey: String
    var tagKey: String
    var outdatedKey: String
    var covered = false

    static func == (a: WDRefItem, b: WDRefItem) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var mdnURL: URL? {
        if let path = mdnPath { return URL(string: "https://developer.mozilla.org/en-US/docs/" + path) }
        let q = title.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
        return URL(string: "https://developer.mozilla.org/en-US/search?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q))
    }
    var mdnIsSearch: Bool { mdnPath == nil }
}

// MARK: - Index

@MainActor
@Observable
final class WDRefIndex {
    static let shared = WDRefIndex()

    var items: [WDRefItem] = []
    var byID: [String: WDRefItem] = [:]
    var version = ""
    var generated = ""
    var loaded = false
    var refreshing = false
    var refreshMessage: String?
    var refreshFailed = false
    /// An entry another tool wants shown the next time Web Reference opens.
    var pendingSelection: String?

    nonisolated private static let refreshedFile = "webref-features.json"

    func load() async {
        guard !loaded else { return }
        let result = await Task.detached { () -> ([WDRefItem], WDRefFile?)? in
            guard let curatedURL = Bundle.main.url(forResource: "curated", withExtension: "json", subdirectory: "WebRef"),
                  let curated = try? JSONDecoder().decode(WDRefCuratedFile.self, from: Data(contentsOf: curatedURL)) else { return nil }
            var file: WDRefFile?
            if let data = try? Data(contentsOf: WD.file(Self.refreshedFile)), let f = try? JSONDecoder().decode(WDRefFile.self, from: data), f.features.count > 400 { file = f }
            if file == nil, let url = Bundle.main.url(forResource: "features", withExtension: "json", subdirectory: "WebRef"),
               let f = try? JSONDecoder().decode(WDRefFile.self, from: Data(contentsOf: url)) { file = f }
            guard let file else { return nil }
            return (Self.buildItems(curated: curated.entries, file: file), file)
        }.value
        guard let (built, file) = result, let file else { return }
        apply(built, file)
    }

    private func apply(_ built: [WDRefItem], _ file: WDRefFile) {
        items = built
        byID = Dictionary(uniqueKeysWithValues: built.map { ($0.id, $0) })
        version = file.version
        generated = file.generated
        loaded = true
    }

    // MARK: Building

    nonisolated private static func norm(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    nonisolated private static func versionNumber(_ v: String) -> [Int] {
        v.replacingOccurrences(of: "≤", with: "").split(separator: ".").map { Int($0) ?? 0 }
    }

    nonisolated private static func isNewer(_ a: String, than b: String) -> Bool {
        let x = versionNumber(a), y = versionNumber(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    nonisolated private static let browsers: [(key: String, name: String)] = [("chrome", "Chrome"), ("edge", "Edge"), ("firefox", "Firefox"), ("safari", "Safari")]

    nonisolated static func buildItems(curated: [WDRefCurated], file: WDRefFile) -> [WDRefItem] {
        let features = Dictionary(uniqueKeysWithValues: file.features.map { ($0.id, $0) })
        var items: [WDRefItem] = []
        var referenced = Set<String>()

        func merge(_ ids: [String]) -> (WDRefBaseline?, String?, [(browser: String, version: String)]) {
            let fs = ids.compactMap { features[$0] }
            guard !fs.isEmpty else { return (nil, nil, []) }
            let baseline: WDRefBaseline = fs.contains { $0.b == "none" } ? .limited : (fs.contains { $0.b == "low" } ? .newly : .widely)
            var since: String?
            if baseline != .limited { since = fs.compactMap { baseline == .widely ? $0.hi : $0.lo }.max() }
            var support: [(String, String)] = []
            for b in browsers {
                var best: String?
                var missing = false
                for f in fs {
                    guard let v = f.s[b.key] else { missing = true; continue }
                    if best == nil || isNewer(v, than: best!) { best = v }
                }
                if let best, !missing { support.append((b.name, best.replacingOccurrences(of: "≤", with: ""))) } else { support.append((b.name, "—")) }
            }
            return (baseline, since, support)
        }

        for c in curated {
            referenced.formUnion(c.wf)
            let (baseline, since, support) = merge(c.wf)
            let kind = WDRefKind(rawValue: c.kind) ?? .other
            let discouraged = c.wf.compactMap { features[$0]?.x }.first
            let source: WDRefItem.Source = c.type == "outdated" ? .pattern : .curated
            items.append(WDRefItem(
                id: "c:" + c.id, source: source, title: c.title, kind: kind, summary: c.summary, tags: c.tags,
                baseline: baseline, since: since, support: support, mdnPath: c.mdn ?? c.wf.compactMap { features[$0]?.m }.first,
                spec: c.wf.compactMap { features[$0]?.sp }.first, examples: c.examples ?? [], note: c.note, outdated: c.outdated, modern: c.modern,
                lang: c.lang ?? (kind == .css ? "css" : kind == .html ? "html" : "js"), deprecated: discouraged?.reason,
                alternatives: (discouraged?.alt ?? []).map { "f:" + $0 }, featureIDs: c.wf,
                searchKey: norm(c.title + " " + c.summary), tagKey: " " + c.tags.joined(separator: " ") + " ", outdatedKey: norm((c.outdated ?? "") + " " + (c.modern ?? "") + " " + c.examples_text)))
        }

        for f in file.features {
            let (baseline, since, support) = merge([f.id])
            let kind = WDRefKind(rawValue: f.k) ?? .other
            let title = f.name
            items.append(WDRefItem(
                id: "f:" + f.id, source: .feature, title: title, kind: kind, summary: f.d, tags: [f.id] + (f.g ?? []),
                baseline: baseline, since: since, support: support, mdnPath: f.m, spec: f.sp, examples: [], note: nil, outdated: nil, modern: nil,
                lang: kind == .css ? "css" : kind == .html ? "html" : "js", deprecated: f.x?.reason, alternatives: (f.x?.alt ?? []).map { "f:" + $0 },
                featureIDs: [f.id], searchKey: norm(title + " " + f.d), tagKey: " " + norm(f.id + " " + (f.g ?? []).joined(separator: " ")) + " ", outdatedKey: "",
                covered: referenced.contains(f.id)))
        }
        return items
    }

    // MARK: Search

    enum Filter: Hashable { case all, html, css, js, modern, deprecated }

    func search(_ query: String, filter: Filter, limit: Int = 80) -> [WDRefItem] {
        func allowed(_ i: WDRefItem) -> Bool {
            switch filter {
            case .all: true
            case .html: i.kind == .html
            case .css: i.kind == .css
            case .js: i.kind == .js || i.kind == .api
            case .modern: i.source == .pattern
            case .deprecated: i.deprecated != nil || i.source == .pattern
            }
        }
        let stop: Set<String> = ["a", "an", "the", "to", "how", "do", "i", "in", "of", "for", "with", "my", "on", "is", "it", "and", "or", "make", "can", "use", "using", "what", "does", "get", "set", "an"]
        let all = Self.norm(query).split(separator: " ").map(String.init)
        let tokens = all.filter { !stop.contains($0) }.isEmpty ? all : all.filter { !stop.contains($0) }
        if tokens.isEmpty {
            // No query: the curated guides first, grouped by kind.
            return items.filter { $0.source != .feature && allowed($0) }.prefix(limit * 3).map { $0 }
        }
        func run(requireAll: Bool) -> [WDRefItem] {
        var scored: [(WDRefItem, Int)] = []
        for item in items where allowed(item) {
            let titleKey = Self.norm(item.title)
            let titleWords = titleKey.split(separator: " ").map(String.init)
            var total = 0
            var ok = true
            var matched = 0
            for t in tokens {
                var s = 0
                if titleKey == t { s = max(s, 120) }
                else if titleWords.contains(t) { s = max(s, 90) }
                else if titleWords.contains(where: { $0.hasPrefix(t) }) { s = max(s, 70) }
                else if titleKey.contains(t) { s = max(s, 45) }
                if item.tagKey.contains(" " + t + " ") { s = max(s, 60) }
                else if item.tagKey.contains(" " + t) { s = max(s, 36) }
                if item.searchKey.contains(t) { s = max(s, 14) }
                if item.outdatedKey.contains(t) { s = max(s, 30) }
                if s == 0 { if requireAll { ok = false; break }; continue }
                matched += 1
                total += s
            }
            guard ok, matched > 0 else { continue }
            if item.source == .curated { total += 60 } else if item.source == .pattern { total += 40 }
            if item.covered { total -= 35 }
            if item.deprecated != nil { total -= 5 }
            scored.append((item, total))
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }.prefix(limit).map(\.0)
        }
        let strict = run(requireAll: true)
        return strict.isEmpty && tokens.count > 1 ? run(requireAll: false) : strict
    }

    // MARK: Refresh

    static let sourceURL = URL(string: "https://cdn.jsdelivr.net/npm/web-features@latest/data.json")!
    static let versionURL = URL(string: "https://cdn.jsdelivr.net/npm/web-features@latest/package.json")!

    /// Downloads the latest web-features data and rebuilds the index. The old data stays if anything goes wrong.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        refreshFailed = false
        refreshMessage = "Downloading the latest Baseline data…"
        defer { refreshing = false }
        do {
            var request = URLRequest(url: Self.sourceURL, timeoutInterval: 60)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw RefreshError.message("The server answered with an error.") }
            guard data.count < 40_000_000 else { throw RefreshError.message("The download was larger than expected, so it was ignored.") }
            var version = "latest"
            if let (vd, _) = try? await URLSession(configuration: .ephemeral).data(from: Self.versionURL),
               let obj = try? JSONSerialization.jsonObject(with: vd) as? [String: Any], let v = obj["version"] as? String, v.count < 20 { version = v }
            refreshMessage = "Processing…"
            let file = try await Task.detached { try Self.transform(data, version: version) }.value
            let encoded = try JSONEncoder().encode(file)
            try encoded.write(to: WD.file(Self.refreshedFile), options: .atomic)
            guard let curatedURL = Bundle.main.url(forResource: "curated", withExtension: "json", subdirectory: "WebRef"),
                  let curated = try? JSONDecoder().decode(WDRefCuratedFile.self, from: Data(contentsOf: curatedURL)) else { throw RefreshError.message("The built-in guides couldn't be read.") }
            let built = await Task.detached { Self.buildItems(curated: curated.entries, file: file) }.value
            apply(built, file)
            refreshMessage = "Updated to web-features \(version): \(file.features.count) features."
        } catch RefreshError.message(let text) {
            refreshFailed = true
            refreshMessage = text
        } catch {
            refreshFailed = true
            refreshMessage = "Couldn't update: " + error.localizedDescription
        }
    }

    enum RefreshError: Error { case message(String) }

    /// Reduces the web-features JSON to the compact shape the app uses (same shape as the bundled copy).
    nonisolated static func transform(_ data: Data, version: String) throws -> WDRefFile {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let features = root["features"] as? [String: Any], features.count > 500 else {
            throw RefreshError.message("The downloaded data wasn't in the expected format, so nothing was changed.")
        }
        var out: [WDRefFeature] = []
        for (id, raw) in features.sorted(by: { $0.key < $1.key }) {
            guard let f = raw as? [String: Any], (f["kind"] as? String) == "feature", let name = f["name"] as? String else { continue }
            let status = f["status"] as? [String: Any] ?? [:]
            let baseline: String = (status["baseline"] as? String).flatMap { ["high", "low"].contains($0) ? $0 : nil } ?? "none"
            var support: [String: String] = [:]
            for (k, v) in (status["support"] as? [String: String]) ?? [:] where ["chrome", "edge", "firefox", "safari", "chrome_android", "safari_ios", "firefox_android"].contains(k) { support[k] = v }
            let compat = f["compat_features"] as? [String] ?? []
            var feature = WDRefFeature(id: id, name: name, d: f["description"] as? String ?? "", k: kind(compat, groups: f["group"] as? [String] ?? []), b: baseline, s: support)
            feature.lo = (status["baseline_low_date"] as? String)?.replacingOccurrences(of: "≤", with: "")
            feature.hi = (status["baseline_high_date"] as? String)?.replacingOccurrences(of: "≤", with: "")
            feature.sp = (f["spec"] as? [String])?.first
            feature.m = mdnPath(compat)
            feature.g = f["group"] as? [String]
            if let dd = f["discouraged"] as? [String: Any] { feature.x = .init(reason: dd["reason"] as? String ?? "", alt: dd["alternatives"] as? [String] ?? []) }
            out.append(feature)
        }
        let day = ISO8601DateFormatter().string(from: .now).prefix(10)
        return WDRefFile(version: version, generated: String(day), features: out)
    }

    nonisolated private static func kind(_ compat: [String], groups: [String]) -> String {
        var counts: [String: Int] = ["html": 0, "css": 0, "js": 0, "api": 0]
        for key in compat {
            switch key.split(separator: ".").first.map(String.init) ?? "" {
            case "html": counts["html", default: 0] += 1
            case "css": counts["css", default: 0] += 1
            case "javascript": counts["js", default: 0] += 1
            case "api", "svg", "webassembly": counts["api", default: 0] += 1
            default: break
            }
        }
        if let best = counts.max(by: { $0.value < $1.value }), best.value > 0 { return best.key }
        if groups.contains(where: { $0.hasPrefix("css") }) { return "css" }
        if groups.contains(where: { $0.hasPrefix("html") }) { return "html" }
        return "other"
    }

    nonisolated private static func mdnPath(_ keys: [String]) -> String? {
        let simple = keys.filter { $0.filter { $0 == "." }.count == 2 }
        let known = simple.filter { k in let p = k.split(separator: "."); return p.count == 3 && ["elements", "properties", "at-rules", "builtins", "operators", "statements"].contains(String(p[1])) }
        if known.count == 1 {
            let p = known[0].split(separator: ".").map(String.init)
            switch (p[0], p[1]) {
            case ("html", "elements"): return "Web/HTML/Element/" + p[2]
            case ("css", "properties"): return "Web/CSS/" + p[2]
            case ("css", "at-rules"): return "Web/CSS/@" + p[2]
            case ("javascript", "builtins"): return "Web/JavaScript/Reference/Global_Objects/" + p[2]
            case ("javascript", "operators"): return "Web/JavaScript/Reference/Operators/" + p[2]
            case ("javascript", "statements"): return "Web/JavaScript/Reference/Statements/" + p[2]
            default: return nil
            }
        }
        let interfaces = keys.filter { $0.hasPrefix("api.") && $0.filter { $0 == "." }.count == 1 }
        if interfaces.count == 1, !keys.contains(where: { $0.hasPrefix("html.") || $0.hasPrefix("css.") || $0.hasPrefix("javascript.") }) {
            return "Web/API/" + interfaces[0].dropFirst(4)
        }
        return nil
    }
}

extension WDRefCurated {
    /// Example code joined for searching ("float: left" finds the pattern that replaces it).
    var examples_text: String { (examples ?? []).map(\.code).joined(separator: " ") }
}
