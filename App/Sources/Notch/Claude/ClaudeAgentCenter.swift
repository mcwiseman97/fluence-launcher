import AppKit
import Observation
import SwiftUI

/// One Claude Code session (a terminal, the desktop app's Code tab, an IDE) as the hooks describe it.
struct ClaudeSession: Identifiable, Equatable {
    enum State: Equatable {
        case working
        /// A permission or question is waiting in the notch.
        case needsApproval
        /// Claude asked for input and is idle on it.
        case waiting
        /// Claude finished its turn; it is yours.
        case finished
    }

    let id: String
    var cwd: String
    var state: State
    /// What it is doing now (the tool in use) or what it said last.
    var detail: String
    var prompt: String
    var updated: Date
    /// Offers a text reply (Stop is being held open for one).
    var canReply = false
    var branch: String?
    var model: String?
    var mode: String?
    /// When the current turn began (the last prompt), for the live timer; the length it took once it has finished.
    var turnStart: Date?
    var turnLength: TimeInterval?
    var toolCount = 0
    var messages = 0
    /// The last few things it did, newest last.
    var recent: [ToolStep] = []

    struct ToolStep: Equatable, Identifiable {
        let id = UUID()
        let tool: String
        let line: String
    }

    var project: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? String(localized: "Claude") : name
    }
}

/// A question or permission Claude is blocked on, answerable from the notch.
struct ClaudeRequest: Identifiable {
    struct Question: Equatable {
        var text: String
        var header: String
        var options: [String]
        var multiSelect: Bool
    }

    enum Kind { case permission, question, plan }

    let id = UUID()
    let sessionID: String
    let kind: Kind
    let toolName: String
    /// A short readable line: the command, the file, the URL.
    let summary: String
    let detail: String
    let questions: [Question]
    let rawInput: [String: Any]
    let canAlwaysAllow: Bool
    let received = Date()
    fileprivate let responder: ClaudeHookResponder
}

/// A Stop hook held open so a typed reply can carry on the turn.
private struct HeldStop {
    let sessionID: String
    let responder: ClaudeHookResponder
}

/// Everything the Claude hooks report: sessions, the requests waiting on you, and what the notch does about them.
@MainActor
@Observable
final class ClaudeAgentCenter {
    static let shared = ClaudeAgentCenter()

    private(set) var sessions: [ClaudeSession] = []
    private(set) var requests: [ClaudeRequest] = []
    @ObservationIgnored private var held: [String: HeldStop] = [:]
    @ObservationIgnored private var flashed: Set<String> = []

    /// Switches the whole feature: the socket listens only while this is on.
    var isEnabled: Bool { ClaudeAgentSettings.shared.enabled }

    // MARK: Lifecycle

    /// Starts or stops listening to match the setting. Cheap to call whenever settings change.
    func apply() {
        if ClaudeAgentSettings.shared.enabled {
            ClaudeHookServer.shared.start { payload, responder in ClaudeAgentCenter.shared.receive(payload, responder: responder) }
        } else {
            ClaudeHookServer.shared.stop()
            releaseAll()
            sessions = []
        }
    }

    private func releaseAll() {
        for request in requests { request.responder.release() }
        for stop in held.values { stop.responder.release() }
        requests = []
        held = [:]
    }

    // MARK: Events

    /// Called from the socket. Returns true when the call is held open for an answer.
    func receive(_ payload: [String: Any], responder: ClaudeHookResponder) -> Bool {
        pruneStale()
        guard ClaudeAgentSettings.shared.enabled, let event = payload["hook_event_name"] as? String,
              let sessionID = payload["session_id"] as? String, !sessionID.isEmpty else { return false }
        let cwd = payload["cwd"] as? String ?? ""
        var session = sessions.first { $0.id == sessionID } ?? ClaudeSession(id: sessionID, cwd: cwd, state: .finished, detail: "", prompt: "", updated: Date())
        if !cwd.isEmpty, cwd != session.cwd || session.branch == nil { session.cwd = cwd; session.branch = Self.branch(in: cwd) }
        if let mode = payload["permission_mode"] as? String { session.mode = mode }
        if let model = payload["model"] as? String, !model.isEmpty { session.model = model }
        session.updated = Date()
        var holds = false

        switch event {
        case "SessionStart":
            session.state = .finished
            session.detail = String(localized: "Ready")
            session.canReply = false
        case "SessionEnd":
            dropSession(sessionID)
            return false
        case "UserPromptSubmit":
            releaseHeldStop(sessionID)
            supersedeRequests(sessionID, matching: nil)
            session.state = .working
            session.prompt = Self.clip(payload["prompt"] as? String ?? "", 160)
            session.detail = String(localized: "Thinking")
            session.turnStart = Date()
            session.messages += 1
            session.turnLength = nil
            session.toolCount = 0
            session.recent = []
            session.canReply = false
        case "PreToolUse":
            // Claude moved on to another tool, so an earlier question was answered in its own window.
            supersedeRequests(sessionID, matching: (payload["tool_name"] as? String ?? "", payload["tool_input"] as? [String: Any] ?? [:]))
            // Only claim "working" if nothing is waiting on you: the permission prompt comes after this event.
            if !requests.contains(where: { $0.sessionID == sessionID }) { session.state = .working }
            let toolName = payload["tool_name"] as? String ?? ""
            session.detail = Self.friendly(toolName, payload["tool_input"] as? [String: Any] ?? [:])
            session.canReply = false
            if session.turnStart == nil || session.state == .finished { session.turnStart = session.turnStart ?? Date() }
            session.toolCount += 1
            session.recent.append(.init(tool: toolName, line: session.detail))
            if session.recent.count > 4 { session.recent.removeFirst(session.recent.count - 4) }
        case "PostToolUse":
            if !requests.contains(where: { $0.sessionID == sessionID }) { session.state = .working }
        case "PermissionRequest":
            let request = makeRequest(sessionID: sessionID, payload: payload, responder: responder)
            requests.append(request)
            session.state = .needsApproval
            session.detail = request.summary
            holds = true
            attention(session: session)
        case "Notification":
            let type = payload["notification_type"] as? String ?? ""
            // A permission prompt is already shown from its own hook, with buttons.
            if type == "permission_prompt", requests.contains(where: { $0.sessionID == sessionID }) { return false }
            if type == "idle_prompt" || type == "elicitation_dialog" || type == "permission_prompt" {
                session.state = type == "idle_prompt" ? .waiting : .needsApproval
                session.detail = Self.clip(payload["message"] as? String ?? String(localized: "Waiting for you"), 120)
                attention(session: session)
            }
        case "Stop":
            session.state = .finished
            session.detail = Self.clip(payload["last_assistant_message"] as? String ?? String(localized: "Finished"), 260)
            if let start = session.turnStart { session.turnLength = Date().timeIntervalSince(start) }
            // A second Stop in a row means a reply already carried it on once: don't hold again forever.
            let already = payload["stop_hook_active"] as? Bool ?? false
            if ClaudeAgentSettings.shared.allowReplies, !already {
                releaseHeldStop(sessionID)
                held[sessionID] = HeldStop(sessionID: sessionID, responder: responder)
                session.canReply = true
                holds = true
            }
            supersedeRequests(sessionID, matching: nil)
            attention(session: session)
        default:
            return false
        }
        store(session)
        return holds
    }

    /// Drops a session's waiting requests because Claude has carried on without the notch's answer (it was answered in
    /// Claude's own window). A tool event that is the very call being asked about came first and doesn't count.
    private func supersedeRequests(_ sessionID: String, matching call: (String, [String: Any])?) {
        let gone = requests.filter { request in
            guard request.sessionID == sessionID else { return false }
            if let call, call.0 == request.toolName, NSDictionary(dictionary: call.1).isEqual(to: request.rawInput.filter { $0.key != "__suggestions" }) { return false }
            return true
        }
        guard !gone.isEmpty else { return }
        for request in gone { request.responder.release() }
        requests.removeAll { request in gone.contains { $0.id == request.id } }
    }

    private func store(_ session: ClaudeSession) {
        withAnimation(FluenceMotion.swap) {
            if let index = sessions.firstIndex(where: { $0.id == session.id }) { sessions[index] = session } else { sessions.append(session) }
            sessions.sort { Self.rank($0) != Self.rank($1) ? Self.rank($0) < Self.rank($1) : $0.updated > $1.updated }
        }
        NotchDisplays.callChanged()
    }

    private static func rank(_ session: ClaudeSession) -> Int {
        switch session.state {
        case .needsApproval: 0
        case .waiting: 1
        case .working: 2
        case .finished: 3
        }
    }

    private func dropSession(_ id: String) {
        for request in requests where request.sessionID == id { request.responder.release() }
        requests.removeAll { $0.sessionID == id }
        releaseHeldStop(id)
        withAnimation(FluenceMotion.swap) { sessions.removeAll { $0.id == id } }
        NotchDisplays.callChanged()
    }

    private func releaseHeldStop(_ id: String) {
        held.removeValue(forKey: id)?.responder.release()
        if let index = sessions.firstIndex(where: { $0.id == id }), sessions[index].canReply { sessions[index].canReply = false }
    }

    /// The socket closed on a held call: Claude's own window answered it, or it timed out.
    func responderFinished(_ responder: ClaudeHookResponder) {
        if let request = requests.first(where: { $0.responder === responder }) {
            requests.removeAll { $0.id == request.id }
            if let index = sessions.firstIndex(where: { $0.id == request.sessionID }), sessions[index].state == .needsApproval,
               !requests.contains(where: { $0.sessionID == request.sessionID }) {
                sessions[index].state = .working
                sessions[index].detail = String(localized: "Working")
            }
        }
        if let id = held.first(where: { $0.value.responder === responder })?.key {
            held.removeValue(forKey: id)
            if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].canReply = false }
        }
        NotchDisplays.callChanged()
    }

    // MARK: Answers

    func allow(_ request: ClaudeRequest, always: Bool = false, answers: [String: String]? = nil) {
        var decision: [String: Any] = ["behavior": "allow"]
        if let answers, request.kind == .question {
            var input = request.rawInput
            input["answers"] = answers
            decision["updatedInput"] = input
        }
        if always, request.canAlwaysAllow, let suggestions = request.rawInput["__suggestions"] { decision["updatedPermissions"] = suggestions }
        finish(request, decision: decision)
    }

    func deny(_ request: ClaudeRequest, message: String? = nil) {
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        finish(request, decision: ["behavior": "deny", "message": text.isEmpty ? String(localized: "Denied from the Fluence notch.") : String(localized: "The user replied from the Fluence notch: \(text)")])
    }

    /// Gives the question back to Claude Code's own window.
    func askInClaude(_ request: ClaudeRequest) {
        request.responder.release()
    }

    private func finish(_ request: ClaudeRequest, decision: [String: Any]) {
        let body: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        if let data = try? JSONSerialization.data(withJSONObject: body), let text = String(data: data, encoding: .utf8) {
            request.responder.respond(text)
        } else {
            request.responder.release()
        }
        requests.removeAll { $0.id == request.id }
        if let index = sessions.firstIndex(where: { $0.id == request.sessionID }), !requests.contains(where: { $0.sessionID == request.sessionID }) {
            sessions[index].state = .working
            sessions[index].detail = String(localized: "Working")
        }
        NotchDisplays.callChanged()
    }

    /// Sends a typed reply to a session that has stopped, carrying the turn on.
    func reply(to sessionID: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let stop = held.removeValue(forKey: sessionID) else { return }
        let body: [String: Any] = ["decision": "block", "reason": String(localized: "The user replied from the Fluence notch. Continue with this: \(trimmed)")]
        if let data = try? JSONSerialization.data(withJSONObject: body), let json = String(data: data, encoding: .utf8) { stop.responder.respond(json) } else { stop.responder.release() }
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].state = .working
            sessions[index].canReply = false
            sessions[index].prompt = Self.clip(trimmed, 90)
            sessions[index].detail = String(localized: "Thinking")
        }
        NotchDisplays.callChanged()
    }

    func dismiss(_ id: String) { dropSession(id) }

    // MARK: Attention

    /// Something needs you: flash the strip, and drop the notch down for a request that has buttons.
    private func attention(session: ClaudeSession) {
        guard ClaudeAgentSettings.shared.alerts else { return }
        let activityCenter = NotchActivityCenter.shared
        switch session.state {
        case .needsApproval:
            activityCenter.flash(symbol: "exclamationmark.bubble.fill", text: session.project, tint: .orange, duration: 5)
        case .waiting:
            activityCenter.flash(symbol: "bubble.left.fill", text: session.project, tint: .orange, duration: 4)
        case .finished:
            activityCenter.flash(symbol: "checkmark.circle.fill", text: session.project, tint: .green, duration: 3)
        case .working: break
        }
        if ClaudeAgentSettings.shared.sound, session.state != .finished { NSSound(named: "Tink")?.play() }
    }

    // MARK: Parsing

    private func makeRequest(sessionID: String, payload: [String: Any], responder: ClaudeHookResponder) -> ClaudeRequest {
        let tool = payload["tool_name"] as? String ?? "Tool"
        var input = payload["tool_input"] as? [String: Any] ?? [:]
        let suggestions = payload["permission_suggestions"]
        if let suggestions { input["__suggestions"] = suggestions }
        var questions: [ClaudeRequest.Question] = []
        var kind = ClaudeRequest.Kind.permission
        if tool == "AskUserQuestion", let list = input["questions"] as? [[String: Any]] {
            kind = .question
            questions = list.compactMap { item in
                guard let text = item["question"] as? String else { return nil }
                let options = (item["options"] as? [[String: Any]])?.compactMap { $0["label"] as? String } ?? []
                return .init(text: text, header: item["header"] as? String ?? "", options: options, multiSelect: item["multiSelect"] as? Bool ?? false)
            }
        } else if tool == "ExitPlanMode" {
            kind = .plan
        }
        let cleanInput = input.filter { $0.key != "__suggestions" }
        let detail = Self.pretty(cleanInput)
        return ClaudeRequest(sessionID: sessionID, kind: kind, toolName: tool, summary: Self.toolLine(tool, cleanInput), detail: detail,
                             questions: questions, rawInput: input, canAlwaysAllow: suggestions != nil, responder: responder)
    }

    /// What a tool call means in words: "Editing CheckoutViewModel.swift", "Running npm test".
    static func friendly(_ tool: String, _ input: [String: Any]) -> String {
        func file() -> String { URL(fileURLWithPath: input["file_path"] as? String ?? input["path"] as? String ?? "").lastPathComponent }
        switch tool {
        case "Edit", "MultiEdit", "NotebookEdit": return String(localized: "Editing \(file())")
        case "Write": return String(localized: "Writing \(file())")
        case "Read": return String(localized: "Reading \(file())")
        case "Bash": return String(localized: "Running \(clip(input["command"] as? String ?? "a command", 90))")
        case "Grep": return String(localized: "Searching for \(clip(input["pattern"] as? String ?? "text", 60))")
        case "Glob", "LS": return String(localized: "Finding files")
        case "WebFetch": return String(localized: "Fetching \(URL(string: input["url"] as? String ?? "")?.host ?? "a page")")
        case "WebSearch": return String(localized: "Searching the web for \(clip(input["query"] as? String ?? "", 60))")
        case "Task", "Agent": return String(localized: "Running a subagent")
        case "TodoWrite": return String(localized: "Updating its to-do list")
        default: return tool.hasPrefix("mcp__") ? String(localized: "Using \(tool.split(separator: "_").last.map(String.init) ?? tool)") : tool
        }
    }

    static func toolLine(_ tool: String, _ input: [String: Any]) -> String {
        let key = ["command", "file_path", "path", "url", "pattern", "query", "description", "prompt"].first { input[$0] is String }
        let value = key.flatMap { input[$0] as? String }.map { clip($0.replacingOccurrences(of: "\n", with: " "), 110) }
        if tool == "AskUserQuestion" { return String(localized: "Has a question for you") }
        if tool == "ExitPlanMode" { return String(localized: "Plan ready for approval") }
        return value.map { "\(tool): \($0)" } ?? tool
    }

    /// The branch checked out in `cwd`, read from .git/HEAD (walking up a few folders). Nil outside a repository.
    static func branch(in cwd: String) -> String? {
        var url = URL(fileURLWithPath: cwd)
        for _ in 0..<5 {
            let head = url.appendingPathComponent(".git/HEAD")
            if let text = try? String(contentsOf: head, encoding: .utf8) {
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasPrefix("ref: refs/heads/") { return String(line.dropFirst(16)) }
                return String(line.prefix(7))
            }
            let parent = url.deletingLastPathComponent()
            if parent == url { break }
            url = parent
        }
        return nil
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    private static func pretty(_ input: [String: Any]) -> String {
        guard !input.isEmpty else { return "" }
        let lines = input.keys.sorted().compactMap { key -> String? in
            let value: String
            switch input[key] {
            case let text as String: value = text
            case let other?: value = (try? JSONSerialization.data(withJSONObject: other, options: [.fragmentsAllowed])).flatMap { String(data: $0, encoding: .utf8) } ?? "\(other)"
            case nil: return nil
            }
            return "\(key): \(value)"
        }
        return clip(lines.joined(separator: "\n"), 900).replacingOccurrences(of: " ", with: " ")
    }

    // MARK: Derived

    var waitingCount: Int { sessions.filter { $0.state == .needsApproval || $0.state == .waiting }.count }
    var workingCount: Int { sessions.filter { $0.state == .working }.count }
    var hasLive: Bool { !sessions.isEmpty }

    /// The strip's activity: an alert while something waits, else a spinner-like glyph while Claude works.
    func activity() -> NotchActivity? {
        guard isEnabled else { return nil }
        if let first = sessions.first(where: { $0.state == .needsApproval }) ?? sessions.first(where: { $0.state == .waiting }) {
            let count = waitingCount
            return NotchActivity(id: "claude-wait", leading: .symbol("exclamationmark.bubble.fill"), trailing: .text(count > 1 ? "\(count)" : first.project),
                                 tint: .orange, module: .claude, accessibilityText: String(localized: "Claude is waiting for you in \(first.project)"))
        }
        if let first = sessions.first(where: { $0.state == .working }) {
            let count = workingCount
            return NotchActivity(id: "claude-work", leading: .symbol("sparkle"), trailing: .text(count > 1 ? "\(count)" : first.project),
                                 tint: Color(red: 0.85, green: 0.47, blue: 0.34), module: .claude,
                                 accessibilityText: String(localized: "Claude is working in \(first.project)"))
        }
        return nil
    }

    /// Whether the peek should show a request with buttons.
    var peekRequest: ClaudeRequest? { isEnabled ? requests.first : nil }

    /// Sessions that went quiet without ending (a terminal closed) fade out after a while.
    func pruneStale() {
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        let stale = sessions.filter { s in s.updated < cutoff && !requests.contains(where: { $0.sessionID == s.id }) }
        for session in stale { dropSession(session.id) }
    }
}
