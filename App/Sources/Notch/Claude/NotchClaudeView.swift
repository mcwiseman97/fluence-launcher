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
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(center.requests) { request in RequestCard(request: request) }
                        ForEach(center.sessions) { session in sessionRow(session) }
                    }
                    .padding(.horizontal, 8).padding(.top, 6)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notch-claude")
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

    private func sessionRow(_ session: ClaudeSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                stateGlyph(session.state)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(session.project).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        Text(session.updated, style: .relative).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.4)).monospacedDigit()
                    }
                    Text(session.detail).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.65)).lineLimit(session.state == .finished ? 2 : 1)
                }
                Spacer(minLength: 6)
                Button { center.dismiss(session.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.primary.opacity(0.35)).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Remove from the list"))
                .accessibilityLabel(String(localized: "Remove \(session.project)"))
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
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-claude-session-\(session.id)")
    }

    private func sendReply(_ session: ClaudeSession) {
        let text = replyDrafts[session.id] ?? ""
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        replyDrafts[session.id] = nil
        center.reply(to: session.id, text: text)
    }

    @ViewBuilder private func stateGlyph(_ state: ClaudeSession.State) -> some View {
        switch state {
        case .working: ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 18, height: 18)
        case .needsApproval: Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.orange).frame(width: 18, height: 18)
        case .waiting: Image(systemName: "bubble.left.fill").foregroundStyle(.orange).frame(width: 18, height: 18)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 18, height: 18)
        }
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
