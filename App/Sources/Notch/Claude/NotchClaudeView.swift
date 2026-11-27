import SwiftUI

private let claudeTint = Color(red: 0.85, green: 0.47, blue: 0.34)

/// A request that appears under the pointer must not catch a click that was meant for something else, so the buttons
/// that approve stay off for a moment after it arrives.
private struct ApprovalArming: ViewModifier {
    let request: ClaudeRequest
    @State private var armed = false
    func body(content: Content) -> some View {
        content
            .disabled(!armed)
            .opacity(armed ? 1 : 0.45)
            .task(id: request.id) {
                armed = false
                let wait = max(0.9 - Date().timeIntervalSince(request.received), 0)
                try? await Task.sleep(for: .seconds(wait))
                armed = true
            }
    }
}

private extension View {
    func armed(for request: ClaudeRequest) -> some View { modifier(ApprovalArming(request: request)) }
}

/// The drop-down row: one request with its buttons, so Claude can be answered without opening the notch.
struct ClaudePeekRow: View {
    let request: ClaudeRequest
    private let center = ClaudeAgentCenter.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 18)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(project).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                NotchMarquee(text: request.summary, font: .system(size: 12.5, weight: .semibold))
            }
            Spacer(minLength: 6)
            if request.kind == .permission {
                NotchPillButton(title: String(localized: "Deny"), symbol: "xmark", tint: .red, identifier: "peek-claude-deny") { center.deny(request) }
                NotchPillButton(title: String(localized: "Allow"), symbol: "checkmark", tint: .green, prominent: true, identifier: "peek-claude-allow") { center.allow(request) }
                    .armed(for: request)
            } else {
                NotchPillButton(title: String(localized: "Open"), symbol: "arrow.up.left.and.arrow.down.right", tint: .orange, prominent: true, identifier: "peek-claude-open") {
                    NotchController.shared.expand(to: .claude)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("peek-claude")
    }

    private var project: String {
        ClaudeAgentCenter.shared.sessions.first { $0.id == request.sessionID }?.project ?? String(localized: "Claude")
    }
}

/// The Agents page: every Claude, Codex and Cursor session, and the requests waiting on you.
struct NotchClaudeView: View {
    private let center = ClaudeAgentCenter.shared
    private let settings = ClaudeAgentSettings.shared
    @State private var replyDrafts: [String: String] = [:]

    var body: some View {
        Group {
            if !settings.enabled {
                setup
            } else if center.sessions.isEmpty {
                empty
            } else {
                VStack(spacing: 6) {
                    header
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(center.requests) { request in RequestCard(request: request) }
                            ForEach(active) { session in row(session) }
                            if !recent.isEmpty {
                                HStack {
                                    Text("Recent").font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary.opacity(0.45))
                                    Spacer()
                                }
                                .padding(.horizontal, 6).padding(.top, 4)
                                ForEach(recent) { session in row(session) }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.never)
                }
                .padding(.horizontal, 8).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notch-claude")
        .task { await center.refreshExternal() }
    }

    private var active: [ClaudeSession] { center.sessions.filter { $0.state != .finished } }
    private var recent: [ClaudeSession] { center.sessions.filter { $0.state == .finished } }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
            Text("Agents").font(.system(size: 16, weight: .bold, design: .rounded))
            HStack(spacing: 5) {
                Circle().fill(active.isEmpty ? Color.gray : Color.green).frame(width: 7, height: 7)
                Text(active.isEmpty ? "Idle" : "\(active.count) active").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(active.isEmpty ? Color.primary.opacity(0.5) : Color.green)
            }
            if center.waitingCount > 0 {
                Label("\(center.waitingCount) waiting", systemImage: "hand.raised.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.orange)
                    .padding(.horizontal, 8).frame(height: 21).background(Capsule().fill(.orange.opacity(0.16)))
            }
            Spacer()
            if !recent.isEmpty {
                Button { recent.forEach { center.dismiss($0.id) } } label: {
                    Label("Clear done", systemImage: "xmark.circle").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("notch-claude-clear")
            }
        }
        .padding(.horizontal, 6)
    }

    private func pill(_ text: String, _ tint: Color, filled: Bool = true) -> some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
            .foregroundStyle(tint).padding(.horizontal, 7).frame(height: 18)
            .background(Capsule().fill(tint.opacity(filled ? 0.18 : 0.1)))
    }

    private func modelTint(_ model: String) -> Color {
        let lower = model.lowercased()
        return lower.contains("opus") ? .orange : lower.contains("sonnet") ? .blue : lower.contains("haiku") ? .green : lower.contains("fable") ? .pink : .purple
    }

    private func statusPill(_ state: ClaudeSession.State) -> some View {
        switch state {
        case .working: pill(String(localized: "Running"), .green)
        case .needsApproval: pill(String(localized: "Approve"), .orange)
        case .waiting: pill(String(localized: "Waiting"), .blue)
        case .finished: pill(String(localized: "Done"), .gray, filled: false)
        }
    }

    private static func agentTint(_ agent: AgentKind) -> Color {
        switch agent {
        case .claude: claudeTint
        case .codex: Color(red: 0.36, green: 0.82, blue: 0.70)
        case .cursor: Color(red: 0.62, green: 0.68, blue: 1.0)
        }
    }

    private func row(_ session: ClaudeSession) -> some View {
        let live = session.state != .finished
        let dot: Color = session.state == .working ? .green : (session.state == .finished ? .gray : .orange)
        let tint = Self.agentTint(session.agent)
        let status = subline(session)
        return VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: session.state == .working ? (session.recent.last.map { Self.toolSymbol($0.tool) } ?? session.agent.symbol) : session.agent.symbol)
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(tint.opacity(live ? 1 : 0.7))
                        .symbolEffect(.variableColor.iterative, isActive: session.state == .working)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.14)))
                    Circle().fill(dot).frame(width: 9, height: 9).overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1.5)).offset(x: 2, y: 2)
                        .symbolEffect(.pulse, isActive: session.state == .needsApproval)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.displayTitle)
                        .font(.system(size: 13.5, weight: .bold)).foregroundStyle(.primary.opacity(live ? 1 : 0.8)).lineLimit(1)
                    HStack(spacing: 6) {
                        pill(session.agent.name, tint).fixedSize()
                        statusPill(session.state).fixedSize()
                        if session.project != session.agent.name, session.project != session.displayTitle {
                            Text(session.project).font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
                        }
                        if let model = session.model { pill(Self.modelName(model), modelTint(model)) }
                        if let mode = session.mode, mode != "default" { pill(Self.modeName(mode), .yellow, filled: false) }
                        if let branch = session.branch {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .bold))
                                Text(branch).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            }
                            .foregroundStyle(.primary.opacity(0.55))
                        }
                    }
                    if !status.isEmpty {
                        Text(status).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    elapsed(session)
                    Text(counts(session)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.55))
                }
                Button { center.dismiss(session.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.primary.opacity(0.3)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Remove from the list"))
                .accessibilityLabel(String(localized: "Remove \(session.displayTitle)"))
            }
            if session.canReply {
                HStack(spacing: 6) {
                    NotchTextField(prompt: String(localized: "Reply to Claude…"),
                                   text: Binding(get: { replyDrafts[session.id] ?? "" }, set: { replyDrafts[session.id] = $0 }),
                                   identifier: "notch-claude-reply-\(session.id)") { sendReply(session) }
                    NotchPillButton(title: String(localized: "Send"), symbol: "arrow.up", tint: claudeTint, prominent: true, identifier: "notch-claude-send") { sendReply(session) }
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(live ? 0.06 : 0.025)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-claude-session-\(session.id)")
    }

    /// The short line under the title: what it is doing, or what it said last.
    private func subline(_ session: ClaudeSession) -> String {
        switch session.state {
        case .working: session.agent == .claude && session.recent.isEmpty ? String(localized: "Thinking…") : AgentText.clean(session.detail, limit: 120)
        case .needsApproval: String(localized: "Waiting for your approval · ") + session.detail
        case .waiting: session.detail
        case .finished: session.detail
        }
    }

    @ViewBuilder private func elapsed(_ session: ClaudeSession) -> some View {
        if session.state != .finished, let start = session.turnStart {
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.75)).frame(maxWidth: 70, alignment: .trailing)
        } else if let length = session.turnLength {
            Text(Self.length(length)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.5))
        } else {
            Text(session.updated, style: .relative).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.4))
        }
    }

    private func counts(_ session: ClaudeSession) -> String {
        session.messages == 0 && session.toolCount == 0 ? "" : "\(session.messages == 1 ? String(localized: "1 msg") : String(localized: "\(session.messages) msgs")) · \(Self.tools(session.toolCount))"
    }

    private var setup: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: 26, weight: .light)).foregroundStyle(claudeTint)
            Text("Agents in the notch").font(.system(size: 14, weight: .semibold))
            Text("See what Claude Code, Codex and Cursor are working on and get a nudge when one needs you. Claude requests can be approved from here.")
                .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.6)).multilineTextAlignment(.center).frame(maxWidth: 420)
            NotchPillButton(title: String(localized: "Turn On"), symbol: "power", tint: claudeTint, prominent: true, identifier: "notch-claude-enable") {
                ClaudeAgentControl.setEnabled(true)
            }
            if let error = ClaudeAgentControl.shared.error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "moon.zzz").font(.system(size: 24, weight: .light)).foregroundStyle(.primary.opacity(0.5))
            Text("No agent sessions yet").font(.system(size: 13, weight: .semibold))
            Text("Start Claude Code, Codex or a Cursor agent. Claude sessions appear within a prompt.")
                .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.55)).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
    }

    static func tools(_ count: Int) -> String { count == 1 ? String(localized: "1 tool") : String(localized: "\(count) tools") }

    /// "42s", "3m 05s", "1h 02m".
    static func length(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(String(format: "%02d", total % 60))s" }
        return "\(total / 3600)h \(String(format: "%02d", (total % 3600) / 60))m"
    }

    static func toolSymbol(_ tool: String) -> String {
        switch tool {
        case "Bash", "BashOutput", "KillShell": "terminal.fill"
        case "Read", "NotebookRead": "doc.text.fill"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": "pencil.line"
        case "Grep", "Glob", "LS": "magnifyingglass"
        case "WebFetch", "WebSearch": "globe"
        case "Task", "Agent": "person.2.fill"
        case "TodoWrite": "checklist"
        case _ where tool.hasPrefix("mcp__"): "puzzlepiece.extension.fill"
        default: "wrench.and.screwdriver.fill"
        }
    }

    /// "claude-opus-5-5" → "Opus 5.5".
    static func modelName(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id }
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init)
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().filter { Int($0) != nil && $0.count < 4 }.joined(separator: ".")
        return family.capitalized + (version.isEmpty ? "" : " " + version)
    }

    static func modeName(_ mode: String) -> String {
        switch mode {
        case "acceptEdits": String(localized: "Auto-edit")
        case "plan": String(localized: "Plan")
        case "bypassPermissions": String(localized: "Bypass")
        default: mode
        }
    }

    private func sendReply(_ session: ClaudeSession) {
        let text = replyDrafts[session.id] ?? ""
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        replyDrafts[session.id] = nil
        center.reply(to: session.id, text: text)
    }

}

/// A permission, question or plan Claude is blocked on, with the buttons to answer it.
private struct RequestCard: View {
    let request: ClaudeRequest
    private let center = ClaudeAgentCenter.shared
    @State private var replying = false
    @State private var reply = ""
    @State private var picks: [String: Set<String>] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(.orange)
                Text(project).font(.system(size: 12.5, weight: .semibold))
                Text(request.toolName).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                Spacer()
                Text(request.received, style: .relative).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.4))
            }
            if request.kind == .question {
                ForEach(request.questions, id: \.text) { question in questionView(question) }
            } else {
                Text(request.detail.isEmpty ? request.summary : request.detail)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.black.opacity(0.25)))
            }
            if replying {
                HStack(spacing: 6) {
                    NotchTextField(prompt: String(localized: "Tell Claude what to do instead…"), text: $reply, identifier: "notch-claude-deny-reason") { sendDeny() }
                    NotchPillButton(title: String(localized: "Deny"), symbol: "arrow.up", tint: .red, prominent: true, identifier: "notch-claude-deny-send") { sendDeny() }
                }
            }
            HStack(spacing: 6) {
                NotchPillButton(title: String(localized: "Deny"), symbol: "xmark", tint: .red, identifier: "notch-claude-deny") { center.deny(request) }
                NotchPillButton(title: replying ? String(localized: "Cancel") : String(localized: "Reply…"), symbol: "text.bubble", tint: .primary, identifier: "notch-claude-reply-toggle") { replying.toggle() }
                Spacer()
                NotchPillButton(title: String(localized: "Ask in Claude"), symbol: "arrow.uturn.backward", tint: .primary, identifier: "notch-claude-defer") { center.askInClaude(request) }
                if request.kind == .permission, request.canAlwaysAllow {
                    NotchPillButton(title: String(localized: "Always Allow"), symbol: "checkmark.shield", tint: .green, identifier: "notch-claude-always") { center.allow(request, always: true) }
                        .armed(for: request)
                }
                if request.kind != .question {
                    NotchPillButton(title: String(localized: "Allow"), symbol: "checkmark", tint: .green, prominent: true, identifier: "notch-claude-allow") { center.allow(request) }
                        .armed(for: request)
                } else {
                    NotchPillButton(title: String(localized: "Answer"), symbol: "checkmark", tint: .green, prominent: true, identifier: "notch-claude-answer") { center.allow(request, answers: answers()) }
                        .armed(for: request)
                        .disabled(request.questions.contains { (picks[$0.text] ?? []).isEmpty })
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.orange.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-claude-request")
    }

    private var icon: String { request.kind == .question ? "questionmark.bubble.fill" : "exclamationmark.bubble.fill" }
    private var project: String { center.sessions.first { $0.id == request.sessionID }?.project ?? String(localized: "Claude") }

    private func sendDeny() {
        center.deny(request, message: reply)
    }

    private func answers() -> [String: String] {
        request.questions.reduce(into: [:]) { result, question in
            let chosen = request.questions.isEmpty ? [] : question.options.filter { (picks[question.text] ?? []).contains($0) }
            result[question.text] = chosen.joined(separator: ", ")
        }
    }

    private func questionView(_ question: ClaudeRequest.Question) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(question.text).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                ForEach(question.options, id: \.self) { option in
                    let selected = (picks[question.text] ?? []).contains(option)
                    Button {
                        var set = picks[question.text] ?? []
                        if question.multiSelect {
                            if selected { set.remove(option) } else { set.insert(option) }
                        } else {
                            set = [option]
                        }
                        picks[question.text] = set
                    } label: {
                        Text(option).font(.system(size: 11.5, weight: .medium)).lineLimit(1).padding(.horizontal, 10).frame(height: 24)
                            .background(Capsule().fill(selected ? Color.orange.opacity(0.85) : Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
