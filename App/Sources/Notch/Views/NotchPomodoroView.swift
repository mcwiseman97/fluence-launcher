import SwiftUI

/// Pomodoro: the ring and time left, where you are in the cycle, and the lengths.
struct NotchPomodoroView: View {
    private let engine = PomodoroEngine.shared
    private let prefs = NotchPreferences.shared

    var body: some View {
        HStack(spacing: 28) {
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let tint = engine.phase == .work ? Color.tomato : .green
                NotchRing(progress: engine.isIdle ? 0 : engine.progress, tint: tint, lineWidth: 10) {
                    VStack(spacing: 2) {
                        Image(systemName: engine.phase.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                        Text(NotchFormat.clock(engine.remaining))
                            .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText(countsDown: true))
                            .accessibilityIdentifier("notch-pomodoro-time")
                        Text(engine.phase.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.6))
                    }
                }
                .frame(width: 200, height: 200)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    ForEach([PomodoroEngine.Phase.work, .shortBreak, .longBreak], id: \.self) { phase in
                        NotchPillButton(title: phase.title, symbol: phase.symbol, tint: phase == .work ? .tomato : .green,
                                        prominent: engine.phase == phase, identifier: "notch-pomodoro-phase-" + phase.rawValue) {
                            engine.reset()
                            engine.start(phase)
                        }
                    }
                }
                HStack(spacing: 6) {
                    ForEach(0..<prefs.data.pomodoroCyclesBeforeLongBreak, id: \.self) { index in
                        Circle().fill(index < engine.completedWork ? Color.tomato : Color.primary.opacity(0.15)).frame(width: 9, height: 9)
                    }
                    Text("\(engine.todayFocusCount) today").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55)).padding(.leading, 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "\(engine.completedWork) of \(prefs.data.pomodoroCyclesBeforeLongBreak) sessions this cycle, \(engine.todayFocusCount) today"))
                HStack(spacing: 12) {
                    NotchIconButton(symbol: engine.isRunning ? "pause.fill" : "play.fill",
                                    label: engine.isRunning ? String(localized: "Pause") : String(localized: "Start"),
                                    size: 50, tint: engine.phase == .work ? .tomato : .green, filled: true, identifier: "notch-pomodoro-toggle") {
                        engine.toggle()
                    }
                    NotchIconButton(symbol: "forward.end.fill", label: String(localized: "Skip"), size: 36, identifier: "notch-pomodoro-skip") { engine.skip() }
                    NotchIconButton(symbol: "arrow.counterclockwise", label: String(localized: "Reset"), size: 36, identifier: "notch-pomodoro-reset") { engine.reset() }
                }
                HStack(spacing: 10) {
                    lengthStepper(String(localized: "Focus"), value: Binding(get: { prefs.data.pomodoroWorkMinutes }, set: { prefs.data.pomodoroWorkMinutes = $0 }), range: 5...120, step: 5)
                    lengthStepper(String(localized: "Break"), value: Binding(get: { prefs.data.pomodoroShortBreakMinutes }, set: { prefs.data.pomodoroShortBreakMinutes = $0 }), range: 1...30, step: 1)
                    lengthStepper(String(localized: "Long"), value: Binding(get: { prefs.data.pomodoroLongBreakMinutes }, set: { prefs.data.pomodoroLongBreakMinutes = $0 }), range: 5...60, step: 5)
                }
                if prefs.data.focusDuringPomodoro, !FocusBridge.shared.isConfigured {
                    Text("Pick a Focus shortcut in Settings to silence notifications while you work.").font(.system(size: 10.5)).foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    private func lengthStepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.primary.opacity(0.5))
            HStack(spacing: 6) {
                Button { value.wrappedValue = max(value.wrappedValue - step, range.lowerBound) } label: { Image(systemName: "minus") }
                    .accessibilityLabel(String(localized: "Shorter \(title)"))
                Text("\(value.wrappedValue)m").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().frame(minWidth: 30)
                Button { value.wrappedValue = min(value.wrappedValue + step, range.upperBound) } label: { Image(systemName: "plus") }
                    .accessibilityLabel(String(localized: "Longer \(title)"))
            }
            .buttonStyle(.plain)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 8).frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-pomodoro-length-" + title)
    }
}
