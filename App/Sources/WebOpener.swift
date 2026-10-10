import AppKit
import FluenceTools

/// Opens web links in the browser macOS reports as the default for https, or
/// in the one chosen under Settings → Links. The system default is never changed.
enum WebOpener {
    static let storageKey = "linkBrowserBundleID"

    struct Browser: Identifiable, Hashable {
        let id: String   // bundle identifier
        let name: String
        let url: URL
    }

    private static let probe = URL(string: "https://example.com")!

    /// What macOS currently uses for web links.
    static var systemDefault: Browser? {
        NSWorkspace.shared.urlForApplication(toOpen: probe).flatMap(browser(at:))
    }

    /// Every installed app that can open web links.
    static var installed: [Browser] {
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: probe)
            .compactMap(browser(at:))
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func open(_ url: URL) {
        let chosen = UserDefaults.standard.string(forKey: storageKey) ?? ""
        let app = chosen.isEmpty
            ? NSWorkspace.shared.urlForApplication(toOpen: url)
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: chosen) ?? NSWorkspace.shared.urlForApplication(toOpen: url)
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private static func browser(at url: URL) -> Browser? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        return Browser(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), url: url)
    }
}

/// The search engine chosen in Settings → General, used by the "Search …" fallback.
enum WebSearchSettings {
    static let engineKey = "searchEngineID"
    static let customKey = "searchEngineCustomTemplate"
    static let defaultCustomTemplate = "https://example.com/search?q={query}"

    static var engine: SearchEngine {
        let defaults = UserDefaults.standard
        return SearchEngine.resolve(id: defaults.string(forKey: engineKey) ?? SearchEngine.google.id,
                                    customTemplate: defaults.string(forKey: customKey) ?? defaultCustomTemplate)
    }
}
