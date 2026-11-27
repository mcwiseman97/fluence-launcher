import Foundation
import SQLite3

/// Reads Codex and Cursor sessions from what those apps already keep on disk. Strictly read-only: nothing is installed
/// into either app and their files are never written. Project folders are not touched, only each app's own data.
enum ExternalAgents {
    /// How far back, and how many of each agent, to list.
    private static let age: TimeInterval = 60 * 24 * 3600
    private static let limit = 4
    /// A turn that has written nothing for this long is taken as abandoned, not still running.
    private static let quiet: TimeInterval = 15 * 60

    static func scan(_ kinds: Set<AgentKind>) -> [ClaudeSession] {
        var result: [ClaudeSession] = []
        if kinds.contains(.codex) { result += codex() }
        if kinds.contains(.cursor) { result += (cursorApp() + cursorCLI() ).sorted { $0.updated > $1.updated }.prefix(limit) }
        return result
    }

    private static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    // MARK: Codex

    /// `~/.codex/state_*.sqlite` lists the threads; each thread's rollout file records its turns.
    private static func codex() -> [ClaudeSession] {
        let root = home.appendingPathComponent(".codex")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        func version(_ name: String) -> Int { Int(name.dropFirst(6).dropLast(7)) ?? 0 }
        guard let name = names.filter({ $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }).max(by: { version($0) < version($1) }) else { return [] }
        let rows = query(root.appendingPathComponent(name), "SELECT * FROM threads ORDER BY updated_at DESC LIMIT 200")
        let cutoff = Date().addingTimeInterval(-age)
        var sessions: [ClaudeSession] = []
        for row in rows where sessions.count < limit {
            // Subagents and Codex's own approval reviews are not sessions the person started.
            guard let id = row["id"], row["archived"] != "1", row["thread_source"] ?? "user" == "user",
                  !(row["source"] ?? "").contains("subagent") else { continue }
            let rollout = URL(fileURLWithPath: row["rollout_path"] ?? "")
            let written = (try? rollout.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let updated = max(Date(timeIntervalSince1970: Double(row["updated_at"] ?? "") ?? 0), written ?? .distantPast)
            guard updated > cutoff else { continue }
            let first = AgentText.clean(row["first_user_message"] ?? row["title"] ?? "", limit: 80)
            var session = ClaudeSession(id: "codex:" + id, agent: .codex, cwd: row["cwd"] ?? "", state: .finished, detail: "",
                                        prompt: first, updated: updated)
            session.title = AgentText.clean(row["name"] ?? row["title"] ?? "", limit: 80)
            session.branch = row["git_branch"]
            session.model = row["model"]
            readRollout(rollout, into: &session)
            sessions.append(session)
        }
        return sessions
    }

    private static func readRollout(_ url: URL, into session: inout ClaudeSession) {
        guard let tail = AgentText.tail(of: url, bytes: 384 * 1024) else { return }
        var running = false
        var interrupted = false
        var said = ""
        var doing = ""
        for line in tail.split(separator: "\n") {
            guard line.count < 100_000, let object = AgentText.json(String(line)), let payload = object["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            switch type {
            case "task_started", "turn_started":
                running = true
                interrupted = false
                doing = ""
                session.turnStart = (payload["started_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            case "task_complete", "turn_complete":
                running = false
                if let last = payload["last_agent_message"] as? String { said = last }
            case "turn_aborted":
                running = false
                interrupted = true
            case "message" where payload["role"] as? String == "assistant":
                let content = payload["content"] as? [[String: Any]] ?? []
                let text = content.compactMap { $0["text"] as? String }.joined(separator: " ")
                if !text.isEmpty { said = text }
            case "function_call", "custom_tool_call", "local_shell_call":
                doing = String(localized: "Using \(payload["name"] as? String ?? "a tool")")
            default:
                break
            }
        }
        // A turn longer than the tail has no start line in view, so a freshly written file with no end counts too.
        let fresh = Date().timeIntervalSince(session.updated) < quiet
        let ended = tail.contains("\"task_complete\"") || tail.contains("\"turn_aborted\"")
        if fresh, running || (!ended && session.turnStart == nil && Date().timeIntervalSince(session.updated) < 60) {
            session.state = .working
            session.detail = doing.isEmpty ? String(localized: "Thinking") : doing
        } else {
            session.turnStart = nil
            let words = AgentText.clean(said, limit: 240)
            session.detail = interrupted || running ? String(localized: "Interrupted") : words
        }
    }

    // MARK: Cursor

    /// The Cursor app's agent chats: `composerHeaders` in its global state database.
    private static func cursorApp() -> [ClaudeSession] {
        let database = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let rows = query(database, "SELECT composerId, lastUpdatedAt, createdAt, value FROM composerHeaders WHERE isSubagent = 0 AND isArchived = 0 ORDER BY recency DESC LIMIT 40")
        let cutoff = Date().addingTimeInterval(-age)
        var sessions: [ClaudeSession] = []
        for row in rows where sessions.count < limit {
            guard let id = row["composerId"], let header = AgentText.json(row["value"] ?? ""), header["isDraft"] as? Bool != true else { continue }
            let title = AgentText.clean(header["name"] as? String ?? "", limit: 80)
            let subtitle = AgentText.clean(header["subtitle"] as? String ?? "", limit: 240)
            // A tab opened and never used has neither.
            guard !title.isEmpty || !subtitle.isEmpty else { continue }
            let updated = Date(timeIntervalSince1970: (Double(row["lastUpdatedAt"] ?? row["createdAt"] ?? "") ?? 0) / 1000)
            guard updated > cutoff else { continue }
            let workspace = ((header["workspaceIdentifier"] as? [String: Any])?["uri"] as? [String: Any])?["fsPath"] as? String
            let repo = (header["trackedGitRepos"] as? [[String: Any]])?.first?["repoPath"] as? String
            var session = ClaudeSession(id: "cursor:" + id, agent: .cursor, cwd: workspace ?? repo ?? "", state: .finished,
                                        detail: subtitle, prompt: "", updated: updated)
            session.title = title
            if header["unifiedMode"] as? String == "plan" { session.mode = "plan" }
            let data = query(database, """
                SELECT json_extract(value, '$.status') AS status, json_array_length(value, '$.generatingBubbleIds') AS generating
                FROM cursorDiskKV WHERE key = ?
                """, bind: "composerData:" + id).first
            let recent = Date().timeIntervalSince(updated) < quiet
            if header["hasBlockingPendingActions"] as? Bool == true, recent {
                session.state = .needsApproval
                session.detail = String(localized: "Waiting for you in Cursor")
            } else if recent, data?["status"] == "generating" || (Int(data?["generating"] ?? "") ?? 0) > 0 {
                session.state = .working
            } else if header["hasPendingPlan"] as? Bool == true, recent {
                session.state = .waiting
                session.detail = String(localized: "Plan ready for review")
            } else if data?["status"] == "aborted", subtitle.isEmpty {
                session.detail = String(localized: "Interrupted")
            }
            sessions.append(session)
        }
        return sessions
    }

    /// The `cursor-agent` command line: one folder per chat under `~/.cursor/chats/<workspace>/<id>`.
    private static func cursorCLI() -> [ClaudeSession] {
        let manager = FileManager.default
        let root = home.appendingPathComponent(".cursor/chats")
        let cutoff = Date().addingTimeInterval(-age)
        var sessions: [ClaudeSession] = []
        for workspace in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for chat in (try? manager.contentsOfDirectory(at: workspace, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: chat.appendingPathComponent("meta.json")),
                      let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      meta["hasConversation"] as? Bool == true else { continue }
                let updated = Date(timeIntervalSince1970: (meta["updatedAtMs"] as? Double ?? 0) / 1000)
                guard updated > cutoff else { continue }
                let history = (try? Data(contentsOf: chat.appendingPathComponent("prompt_history.json")))
                    .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String] } ?? []
                // History is newest first, so the last entry is what the chat started with.
                var session = ClaudeSession(id: "cursor:" + chat.lastPathComponent, agent: .cursor, cwd: meta["cwd"] as? String ?? "",
                                            state: .finished, detail: "", prompt: AgentText.clean(history.last ?? "", limit: 80), updated: updated)
                session.title = AgentText.clean(meta["title"] as? String ?? "", limit: 80)
                session.detail = String(localized: "Command-line chat")
                sessions.append(session)
            }
        }
        return sessions
    }

    // MARK: SQLite

    /// Runs one read-only query. Any failure (missing file, locked, changed schema) yields no rows.
    private static func query(_ url: URL, _ sql: String, bind: String? = nil) -> [[String: String]] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var database: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(database)
        }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(database, 250)
        if sqlite3_prepare_v2(database, sql, -1, &statement, nil) != SQLITE_OK {
            // A write-ahead database whose app is closed cannot be opened read-only the normal way: read it as it stands.
            guard !FileManager.default.fileExists(atPath: url.path + "-wal") else { return [] }
            sqlite3_close(database)
            database = nil
            guard sqlite3_open_v2(url.absoluteString + "?immutable=1", &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        }
        if let bind { sqlite3_bind_text(statement, 1, bind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        var rows: [[String: String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: String] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                guard let text = sqlite3_column_text(statement, column) else { continue }
                let value = String(cString: text)
                if !value.isEmpty { row[String(cString: sqlite3_column_name(statement, column))] = value }
            }
            rows.append(row)
        }
        return rows
    }
}
