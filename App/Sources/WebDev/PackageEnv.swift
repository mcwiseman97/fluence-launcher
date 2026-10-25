import Foundation

// MARK: - Outdated packages

struct WDOutdated: Identifiable, Hashable, Sendable {
    enum Bump: Sendable { case patch, minor, major }
    var name: String
    var current: String
    var wanted: String
    var latest: String
    var isDev: Bool
    var id: String { name }

    var bump: Bump {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").prefix(3).map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let c = parts(current), l = parts(latest)
        guard c.count == 3, l.count == 3 else { return .major }
        if c[0] != l[0] { return .major }
        if c[1] != l[1] { return .minor }
        return .patch
    }

    static func validName(_ name: String) -> Bool {
        name.range(of: #"^(@[a-z0-9~][a-z0-9._~-]*/)?[a-z0-9~][a-z0-9._~-]*$"#, options: .regularExpression) != nil
    }

    static func parse(_ json: String) -> [WDOutdated] {
        guard let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return obj.compactMap { name, value -> WDOutdated? in
            guard let v = value as? [String: Any], validName(name) else { return nil }
            let latest = v["latest"] as? String ?? ""
            let current = v["current"] as? String ?? "—"
            guard !latest.isEmpty else { return nil }
            return WDOutdated(name: name, current: current, wanted: v["wanted"] as? String ?? latest, latest: latest,
                              isDev: (v["type"] as? String) == "devDependencies")
        }.sorted { $0.name < $1.name }
    }
}

struct WDAudit: Sendable {
    var critical = 0, high = 0, moderate = 0, low = 0
    var total: Int { critical + high + moderate + low }
    var failed = false

    static func parse(_ json: String) -> WDAudit {
        guard let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = obj["metadata"] as? [String: Any], let v = meta["vulnerabilities"] as? [String: Any] else { return WDAudit(failed: true) }
        return WDAudit(critical: v["critical"] as? Int ?? 0, high: v["high"] as? Int ?? 0, moderate: v["moderate"] as? Int ?? 0, low: v["low"] as? Int ?? 0)
    }
}

// MARK: - .env files

struct WDEnvVar: Identifiable, Hashable, Sendable {
    var key: String
    /// Never the value itself: at most the first two characters of a long one.
    var masked: String
    var length: Int
    var empty: Bool
    var id: String { key }
    var looksSecret: Bool {
        let k = key.uppercased()
        return ["KEY", "SECRET", "TOKEN", "PASSWORD", "PASSWD", "PRIVATE", "AUTH", "CREDENTIAL"].contains { k.contains($0) }
    }
    var exposedToBrowser: Bool { key.hasPrefix("VITE_") }
}

struct WDEnvFile: Identifiable, Hashable, Sendable {
    var name: String
    var vars: [WDEnvVar]
    var tracked: Bool       // committed to git
    var ignored: Bool       // covered by .gitignore
    var isTemplate: Bool { ["example", "sample", "template", "defaults"].contains { name.lowercased().hasSuffix($0) } }
    var id: String { name }
}

struct WDEnvReport: Sendable {
    var files: [WDEnvFile]
    var missingFromReal: [String]       // in .env.example, not in .env
    var undocumented: [String]          // in .env, not in .env.example
    var isGitRepo: Bool

    static func mask(_ value: String) -> String {
        if value.count <= 6 { return String(repeating: "•", count: max(value.count, 1)) }
        return String(value.prefix(2)) + String(repeating: "•", count: min(value.count - 2, 10))
    }

    /// Reads KEY=VALUE lines. Values are masked immediately; they are never stored in full.
    static func parse(_ text: String) -> [WDEnvVar] {
        var result: [WDEnvVar] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let q = value.first, q == "\"" || q == "'", let end = value.dropFirst().firstIndex(of: q) {
                value = String(value[value.index(after: value.startIndex)..<end])
            } else if let hash = value.range(of: " #") {
                value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            result.append(WDEnvVar(key: key, masked: value.isEmpty ? "" : mask(value), length: value.count, empty: value.isEmpty))
        }
        return result
    }

    static func build(for project: WDNodeProject) async -> WDEnvReport {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: project.url.path)) ?? []).filter { $0 == ".env" || $0.hasPrefix(".env.") }.sorted()
        let isRepo = fm.fileExists(atPath: project.url.appending(path: ".git").path)
        var files: [WDEnvFile] = []
        for name in names {
            guard let text = try? String(contentsOf: project.url.appending(path: name), encoding: .utf8) else { continue }
            var tracked = false, ignored = false
            if isRepo {
                tracked = (await WDGit.run(["ls-files", "--error-unmatch", "--", name], in: project.url)).ok
                ignored = (await WDGit.run(["check-ignore", "-q", "--", name], in: project.url)).ok
            }
            files.append(WDEnvFile(name: name, vars: parse(text), tracked: tracked, ignored: ignored))
        }
        let real = Set(files.filter { !$0.isTemplate }.flatMap { $0.vars.map(\.key) })
        let template = Set(files.filter(\.isTemplate).flatMap { $0.vars.map(\.key) })
        let hasTemplate = files.contains(where: \.isTemplate)
        return WDEnvReport(files: files,
                           missingFromReal: hasTemplate ? template.subtracting(real).sorted() : [],
                           undocumented: hasTemplate ? real.subtracting(template).sorted() : [],
                           isGitRepo: isRepo)
    }
}
