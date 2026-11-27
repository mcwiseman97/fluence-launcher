import Foundation

/// The coding agents the notch lists.
enum AgentKind: String, Sendable, CaseIterable {
    case claude, codex, cursor

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        }
    }

    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .cursor: "cursorarrow"
        }
    }
}

/// One agent session: a Claude Code session as its hooks describe it, or a Codex or Cursor session read from disk.
struct ClaudeSession: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case working
        /// A permission or question is waiting.
        case needsApproval
        /// The agent asked for input and is idle on it.
        case waiting
        /// The agent finished its turn; it is yours.
        case finished
    }

    let id: String
    var agent: AgentKind = .claude
    var cwd: String
    var state: State
    /// What it is doing now (the tool in use) or what it said last.
    var detail: String
    /// The agent's own name for the session, when it has one.
    var title: String = ""
    /// The first thing the person asked, with markup removed. Stands in for a missing title.
    var prompt: String
    var updated: Date
    /// Offers a text reply (Stop is being held open for one).
    var canReply = false
    var branch: String?
    var model: String?
    var mode: String?
    /// Claude's transcript file, where it writes session titles.
    var transcript: String?
    /// When the current turn began (the last prompt), for the live timer; the length it took once it has finished.
    var turnStart: Date?
    var turnLength: TimeInterval?
    var toolCount = 0
    var messages = 0
    /// The last few things it did, newest last.
    var recent: [ToolStep] = []

    struct ToolStep: Equatable, Identifiable, Sendable {
        let id = UUID()
        let tool: String
        let line: String
    }

    var project: String {
        let name = cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? agent.name : name
    }

    /// What the row is headed with: the real title, else the first prompt, else the folder.
    var displayTitle: String {
        if !title.isEmpty { return title }
        return prompt.isEmpty ? project : prompt
    }
}
