import Darwin
import Foundation
import Observation

/// An observe-only rule. Fluence can mark connections that match a block rule or miss every allow rule, and alert about
/// them, but it cannot stop traffic: that needs a network extension, which this app deliberately does not install.
struct ConnRule: Codable, Identifiable, Hashable, Sendable {
    enum Verdict: String, Codable, CaseIterable, Sendable { case allow, block }
    var id = UUID()
    var verdict: Verdict = .block
    /// Part of the app's name (case-insensitive). Empty means any app.
    var app = ""
    /// A hostname or IP with `*` and `?` wildcards (`*.doubleclick.net`, `142.250.*`). Empty means any host.
    var host = ""
    var port: Int?
    var enabled = true
    var note = ""

    func matches(app appName: String, host hostName: String?, ip: String, port remotePort: Int?) -> Bool {
        if !app.isEmpty, !appName.localizedCaseInsensitiveContains(app) { return false }
        if let port, port != remotePort { return false }
        if !host.isEmpty {
            let pattern = host.lowercased()
            let hit = Self.glob(pattern, ip.lowercased()) || (hostName.map { Self.glob(pattern, $0.lowercased()) } ?? false)
            if !hit { return false }
        }
        return true
    }

    static func glob(_ pattern: String, _ text: String) -> Bool {
        // A bare name like "example.com" also covers its subdomains.
        if !pattern.contains("*") && !pattern.contains("?"), text.hasSuffix("." + pattern) { return true }
        return fnmatch(pattern, text, FNM_CASEFOLD) == 0
    }

    /// Whether this rule is specific enough to mean something (a rule matching everything would flag every connection).
    var isEmptyMatcher: Bool { app.isEmpty && host.isEmpty && port == nil }
}

enum RuleMode: String, CaseIterable, Sendable {
    /// Mark only connections that match a block rule.
    case blockList
    /// Mark every internet connection no allow rule covers.
    case allowList
}

enum ConnVerdict: Equatable, Sendable {
    case allowed(String)    // the rule's description
    case violation(String)
    case none
}

enum ConnRuleEngine {
    /// First enabled matching rule wins. In allow-list mode an unmatched internet connection is a violation.
    static func evaluate(_ rules: [ConnRule], mode: RuleMode, app: String, host: String?, ip: String, port: Int?, internet: Bool) -> ConnVerdict {
        for rule in rules where rule.enabled && !rule.isEmptyMatcher && rule.matches(app: app, host: host, ip: ip, port: port) {
            let label = describe(rule)
            return rule.verdict == .allow ? .allowed(label) : .violation(label)
        }
        if mode == .allowList && internet { return .violation("no allow rule covers it") }
        return .none
    }

    static func describe(_ rule: ConnRule) -> String {
        var parts: [String] = []
        parts.append(rule.app.isEmpty ? "any app" : rule.app)
        parts.append(rule.host.isEmpty ? "any host" : rule.host)
        if let port = rule.port { parts.append("port \(port)") }
        return (rule.verdict == .allow ? "Allow " : "Block ") + parts.joined(separator: " → ")
    }
}

@MainActor
@Observable
final class ConnRuleStore {
    static let shared = ConnRuleStore()
    var rules: [ConnRule] { didSet { persist() } }
    var mode: RuleMode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) } }
    @ObservationIgnored private var loaded = false
    static let modeKey = "connMonitorRuleMode"

    init() {
        rules = ToolStorage.load([ConnRule].self, tool: "ConnectionMonitor", file: "rules.json") ?? []
        mode = RuleMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .blockList
        loaded = true
    }

    private func persist() {
        guard loaded else { return }
        ToolStorage.save(rules, tool: "ConnectionMonitor", file: "rules.json")
    }

    func add(_ rule: ConnRule) { rules.append(rule) }
    func remove(_ id: UUID) { rules.removeAll { $0.id == id } }
}
