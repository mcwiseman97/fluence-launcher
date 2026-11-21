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

/// The Claude page: every session Claude Code reports, and the requests waiting on you.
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
                VStack(spacing: 8) {
                    summary
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(center.requests) { request in RequestCard(request: request) }
                            ForEach(center.sessions) { session in sessionCard(session) }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.never)
                }
                .padding(.horizontal, 8).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notch-claude")
    }

    /// One line on the whole picture: how many are working, waiting, done, and how many tools ran.
    private var summary: some View {
        let working = center.workingCount, waiting = center.waitingCount
        let done = center.sessions.filter { $0.state == .finished }.count
        let tools = center.sessions.reduce(0) { $0 + $1.toolCount }
        return HStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 15, weight: .bold)).foregroundStyle(claudeTint)
                .symbolEffect(.variableColor.iterative, isActive: working > 0)
            Text(working + waiting == 0 ? "All quiet" : (waiting > 0 ? "Needs you" : "Claude is working"))
                .font(.system(size: 14, weight: .bold, design: .rounded))
            Spacer(minLength: 8)
            chip("\(working)", "Working", "bolt.fill", claudeTint, working > 0)
            chip("\(waiting)", "Waiting", "hand.raised.fill", .orange, waiting > 0)
            chip("\(done)", "Done", "checkmark", .green, done > 0)
            chip("\(tools)", "Tools", "wrench.and.screwdriver.fill", .blue, tools > 0)
        }
        .padding(.horizontal, 4)
    }

    private func chip(_ value: String, _ label: String, _ symbol: String, _ tint: Color, _ lit: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text(value).font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.system(size: 10.5, weight: .medium)).opacity(0.7)
        }
        .foregroundStyle(lit ? tint : .primary.opacity(0.35))
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill((lit ? tint : Color.white).opacity(lit ? 0.16 : 0.05)))
    }

    private var setup: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 26, weight: .light)).foregroundStyle(claudeTint)
            Text("Claude in the notch").font(.system(size: 14, weight: .semibold))
            Text("See what Claude Code is working on, get a nudge when it needs you, and approve from here. Works with the terminal and the Claude app's Code tab.")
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
            Text("No Claude sessions yet").font(.system(size: 13, weight: .semibold))
            Text("Start Claude Code or send a message in a session. New sessions appear within a prompt.")
                .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.55)).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
    }

    private func tint(_ state: ClaudeSession.State) -> Color {
        switch state {
        case .working: claudeTint
        case .needsApproval, .waiting: .orange
        case .finished: .green
        }
    }

    private func sessionCard(_ session: ClaudeSession) -> some View {
        let tint = tint(session.state)
        return HStack(alignment: .top, spacing: 0) {
            // A bar down the left edge in the state's colour; it breathes while Claude works.
            Capsule().fill(tint.gradient).frame(width: 3)
                .padding(.vertical, 2)
                .opacity(session.state == .working ? 0.9 : 0.7)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    stateTile(session)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(session.project).font(.system(size: 14, weight: .bold, design: .rounded)).lineLimit(1)
                            if let branch = session.branch { tag(branch, "arrow.triangle.branch", .mint) }
                            if let model = session.model { tag(Self.modelName(model), "cpu", .purple) }
                            if let mode = session.mode, mode != "default" { tag(Self.modeName(mode), "shield.lefthalf.filled", .yellow) }
                        }
                        Text(stateLine(session)).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                    }
                    Spacer(minLength: 6)
                    timer(session, tint)
                    Button { center.dismiss(session.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.primary.opacity(0.35)).frame(width: 22, height: 22)
                            .background(Circle().fill(.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Remove from the list"))
                    .accessibilityLabel(String(localized: "Remove \(session.project)"))
                }
                if !session.prompt.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "text.bubble.fill").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.4)).padding(.top, 2)
                        Text(session.prompt).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.7)).lineLimit(2)
                    }
                }
                if session.state == .finished, !session.detail.isEmpty, session.detail != "Ready" {
                    Text(session.detail).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.9)).lineLimit(3)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.green.opacity(0.09)))
                } else if !session.recent.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(session.recent.suffix(2).enumerated()), id: \.element.id) { index, step in
                            let latest = index == min(session.recent.count, 2) - 1 && session.state == .working
                            HStack(spacing: 6) {
                                Image(systemName: Self.toolSymbol(step.tool)).font(.system(size: 10, weight: .semibold)).frame(width: 14)
                                    .foregroundStyle(latest ? tint : .primary.opacity(0.4))
                                Text(step.line).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(.primary.opacity(latest ? 0.95 : 0.45))
                            }
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.28)))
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
            .padding(.leading, 10)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LinearGradient(colors: [tint.opacity(0.13), .white.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(tint.opacity(session.state == .working ? 0.28 : 0.14), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-claude-session-\(session.id)")
    }

    private func stateLine(_ session: ClaudeSession) -> String {
        switch session.state {
        case .working: session.recent.isEmpty ? String(localized: "Thinking…") : String(localized: "Working · \(Self.tools(session.toolCount))")
        case .needsApproval: String(localized: "Waiting for your approval")
        case .waiting: String(localized: "Waiting for you")
        case .finished:
            session.turnLength.map { String(localized: "Finished in \(Self.length($0)) · \(Self.tools(session.toolCount))") } ?? String(localized: "Ready")
        }
    }

    @ViewBuilder private func timer(_ session: ClaudeSession, _ tint: Color) -> some View {
        if session.state == .working, let start = session.turnStart {
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(tint).frame(maxWidth: 64, alignment: .trailing)
        } else {
            Text(session.updated, style: .relative).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.4)).monospacedDigit()
        }
    }

    private func tag(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
            Text(text).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(tint).padding(.horizontal, 6).frame(height: 17)
        .background(Capsule().fill(tint.opacity(0.15)))
    }

    private func stateTile(_ session: ClaudeSession) -> some View {
        let tint = tint(session.state)
        let symbol: String = switch session.state {
        case .working: session.recent.last.map { Self.toolSymbol($0.tool) } ?? "sparkle"
        case .needsApproval: "exclamationmark.bubble.fill"
        case .waiting: "bubble.left.fill"
        case .finished: "checkmark"
        }
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .bold)).foregroundStyle(tint)
            .symbolEffect(.variableColor.iterative, isActive: session.state == .working)
            .symbolEffect(.pulse, isActive: session.state == .needsApproval || session.state == .waiting)
            .frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.18)))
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
