import SwiftUI

/// Claude and ChatGPT usage while building: Claude Code's tokens in the current 5-hour block and today, and the
/// ChatGPT Codex CLI's real plan usage with when it resets.
struct NotchAIUsagePanel: View {
    private let monitor = AIUsageMonitor.shared
    private let prefs = NotchPreferences.shared

    var body: some View {
        VStack(spacing: NotchLayout.gap) {
            HStack(spacing: NotchLayout.gap) {
                claudeCard
                chatGPTCard
            }
            Text("Counted from Claude Code and Codex sessions on this Mac, kept only here. The Claude and ChatGPT apps and websites keep no usage on this Mac.")
                .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { monitor.start() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-ai-usage")
    }

    // MARK: Claude

    private var claudeCard: some View {
        let claude = monitor.claude
        let budget = monitor.claudeBlockBudget
        return NotchCard(tint: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                header(name: "Claude", detail: String(localized: "Claude Code"), symbol: "sparkle", tint: .orange, provider: claude,
                       accessory: AnyView(syncButton))
                HStack(alignment: .center, spacing: 10) {
                    NotchUsageRing(week: monitor.weekFraction(for: "Claude"), window: monitor.fraction(for: "Claude"), tint: .orange, lineWidth: 4)
                        .frame(width: 46, height: 46)
                        .accessibilityIdentifier("notch-ai-claude-ring")
                    VStack(alignment: .leading, spacing: 0) {
                        Text(AIUsageFormat.tokens(claude.blockTokens))
                            .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                            .accessibilityIdentifier("notch-ai-claude-block")
                        Text("tokens this 5-hour block").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                    }
                }
                if budget > 0 {
                    UsageBar(fraction: Double(claude.blockTokens) / Double(budget), tint: .orange)
                    Text("\(AIUsageFormat.percent(Double(claude.blockTokens) / Double(budget)))% of your \(AIUsageFormat.tokens(budget)) budget")
                        .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                    + Text(monitor.claudeBudgetsAreEstimates ? " · " + String(localized: "from your last limit") : "")
                        .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.4))
                }
                if let ends = claude.blockEnds {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let left = max(ends.timeIntervalSince(context.date), 0)
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                            Text("Resets in \(claude.blockEndsExact ? "" : "≈ ")\(NotchFormat.durationShort(left))").fontWeight(.semibold)
                            Text("· \(ends.formatted(date: .omitted, time: .shortened)) · \(claude.blockRequests) requests").foregroundStyle(.primary.opacity(0.55))
                        }
                        .font(.system(size: 11)).lineLimit(1)
                        .accessibilityIdentifier("notch-ai-claude-reset")
                    }
                } else {
                    Label(String(localized: "No block running"), systemImage: "clock").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                }
                if let weekEnds = claude.weekEnds {
                    let week = monitor.weekFraction(for: "Claude")
                    Label((week.map { "\(AIUsageFormat.percent($0))% " + String(localized: "weekly") + " · " } ?? "")
                          + String(localized: "resets \(weekEnds.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"), systemImage: "calendar")
                        .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                        .accessibilityIdentifier("notch-ai-claude-week")
                }
                Spacer(minLength: 0)
                footer(provider: claude, tint: .orange)
            }
        }
    }

    // MARK: ChatGPT

    private var chatGPTCard: some View {
        let codex = monitor.codex
        return NotchCard(tint: .green) {
            VStack(alignment: .leading, spacing: 8) {
                header(name: "ChatGPT", detail: String(localized: "Codex"), symbol: "bubbles.and.sparkles", tint: .green, provider: codex)
                if let percent = codex.shortWindowPercent {
                    HStack(alignment: .center, spacing: 10) {
                        NotchUsageRing(week: monitor.weekFraction(for: "ChatGPT"), window: monitor.fraction(for: "ChatGPT"), tint: .green, lineWidth: 4)
                            .frame(width: 46, height: 46)
                            .accessibilityIdentifier("notch-ai-codex-ring")
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(Int(percent.rounded()))%").font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                                .accessibilityIdentifier("notch-ai-codex-percent")
                            Text("of the 5-hour limit").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                        }
                    }
                    UsageBar(fraction: percent / 100, tint: .green)
                    if let resets = codex.shortWindowResets {
                        Label(resets > Date() ? String(localized: "Resets \(resets.formatted(.relative(presentation: .named)))")
                              : String(localized: "Fresh window, starts with your next request"), systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                    }
                    if let weekly = codex.longWindowPercent {
                        HStack(spacing: 8) {
                            UsageBar(fraction: weekly / 100, tint: .mint).frame(height: 5)
                            Text("\(Int(weekly.rounded()))% weekly").font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                                .fixedSize()
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(AIUsageFormat.tokens(codex.tokensToday)).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("tokens today").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                    }
                    Text("Plan limits show here after your next Codex session.").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                }
                Spacer(minLength: 0)
                footer(provider: codex, tint: .green)
            }
        }
    }

    // MARK: Pieces

    @State private var showingSync = false

    private var syncButton: some View {
        Button { showingSync = true } label: {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22).background(Circle().fill(Color.primary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .help(String(localized: "Sync with Claude's usage panel"))
        .accessibilityLabel(String(localized: "Sync with Claude's usage panel"))
        .accessibilityIdentifier("notch-ai-sync")
        .popover(isPresented: $showingSync, arrowEdge: .bottom) {
            ClaudeSyncForm { showingSync = false }
                .padding(16).frame(width: 330)
                .environment(\.colorScheme, .dark)
                .onAppear { NotchController.shared.holdCount += 1 }
                .onDisappear { NotchController.shared.holdCount -= 1 }
        }
    }

    private func header(name: String, detail: String, symbol: String, tint: Color, provider: AIUsageMonitor.Provider,
                        accessory: AnyView? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 28, height: 28).background(Circle().fill(tint.opacity(0.18)))
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 13.5, weight: .semibold))
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.55))
            }
            Spacer(minLength: 4)
            if let accessory { accessory }
            status(provider)
        }
    }

    @ViewBuilder
    private func status(_ provider: AIUsageMonitor.Provider) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let building = provider.isBuilding(now: context.date)
            HStack(spacing: 5) {
                Circle().fill(building ? Color.green : Color.primary.opacity(0.3)).frame(width: 7, height: 7)
                    .shadow(color: building ? .green : .clear, radius: 3)
                Text(building ? String(localized: "Building now")
                     : provider.lastActivity.map { String(localized: "Idle · \($0.formatted(.relative(presentation: .named)))") } ?? String(localized: "No sessions yet"))
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
            }
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
    }

    private func footer(provider: AIUsageMonitor.Provider, tint: Color) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(AIUsageFormat.tokens(provider.tokensToday)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("today").font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.5))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(AIUsageFormat.tokens(provider.weekTokens)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("7 days").font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.5))
            }
            Spacer(minLength: 4)
            let top = max(provider.days.max() ?? 1, 1)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(provider.days.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(index == provider.days.count - 1 ? tint : tint.opacity(0.4))
                        .frame(width: 7, height: max(CGFloat(provider.days[index]) / CGFloat(top) * 26, 2))
                }
            }
            .frame(height: 26, alignment: .bottom)
            .accessibilityHidden(true)
        }
    }
}

/// A thin usage bar that turns amber then red as it fills.
struct UsageBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let value = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule().fill(value > 0.9 ? Color.red : value > 0.75 ? Color.yellow : tint)
                    .frame(width: max(proxy.size.width * value, value > 0 ? 6 : 0))
            }
        }
        .frame(height: 7)
        .animation(FluenceMotion.value, value: fraction)
        .accessibilityHidden(true)
    }
}

/// Takes the numbers from Claude's own usage panel (the Session limit and Weekly rows) so the ring matches it
/// exactly: the percentages tell Fluence what a full window is, and the reset times fix where each window starts.
struct ClaudeSyncForm: View {
    var done: () -> Void = {}
    @State private var sessionPercent = ""
    @State private var sessionHours = ""
    @State private var sessionMinutes = ""
    @State private var weekPercent = ""
    @State private var weekHours = ""
    @State private var weekMinutes = ""

    private func number(_ text: String) -> Double? { Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }

    private func seconds(_ hours: String, _ minutes: String) -> TimeInterval? {
        guard number(hours) != nil || number(minutes) != nil else { return nil }
        return (number(hours) ?? 0) * 3600 + (number(minutes) ?? 0) * 60
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sync with Claude's usage panel").font(.system(size: 14, weight: .semibold))
                Text("Open Plan usage limits in the Claude app and copy the numbers. Fluence then matches them as you work.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            group(String(localized: "Session limit"), percent: $sessionPercent, hours: $sessionHours, minutes: $sessionMinutes, id: "session")
            group(String(localized: "Weekly · all models"), percent: $weekPercent, hours: $weekHours, minutes: $weekMinutes, id: "week")
            HStack {
                Button(String(localized: "Forget Sync"), role: .destructive) {
                    AIUsageMonitor.shared.clearSync()
                    done()
                }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.red)
                Spacer()
                Button(String(localized: "Cancel")) { done() }
                Button(String(localized: "Sync")) {
                    AIUsageMonitor.shared.sync(sessionPercent: number(sessionPercent), sessionResetsIn: seconds(sessionHours, sessionMinutes),
                                               weekPercent: number(weekPercent), weekResetsIn: seconds(weekHours, weekMinutes))
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("notch-ai-sync-apply")
            }
        }
    }

    private func group(_ title: String, percent: Binding<String>, hours: Binding<String>, minutes: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                field(String(localized: "Used %"), text: percent, width: 70, id: "notch-ai-sync-\(id)-percent")
                Text("resets in").font(.system(size: 11)).foregroundStyle(.secondary)
                field(String(localized: "hr"), text: hours, width: 46, id: "notch-ai-sync-\(id)-hours")
                field(String(localized: "min"), text: minutes, width: 46, id: "notch-ai-sync-\(id)-minutes")
            }
        }
    }

    private func field(_ prompt: String, text: Binding<String>, width: CGFloat, id: String) -> some View {
        TextField("", text: text, prompt: Text(prompt))
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: width)
            .accessibilityLabel(prompt)
            .accessibilityIdentifier(id)
    }
}
