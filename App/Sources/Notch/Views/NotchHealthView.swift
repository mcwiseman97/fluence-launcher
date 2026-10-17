import SwiftUI

/// Desk wellness: rings for breaks, water and mindful minutes, a breathing session, and the 20-20-20 eye break.
struct NotchHealthView: View {
    private let wellness = WellnessStore.shared
    private let prefs = NotchPreferences.shared

    var body: some View {
        let today = wellness.today
        HStack(spacing: 14) {
            ZStack {
                ring(wellness.breakProgress, tint: .pink, diameter: 176)
                ring(wellness.waterProgress, tint: .cyan, diameter: 134)
                ring(wellness.mindfulProgress, tint: .mint, diameter: 92)
                if wellness.isMindful { BreathingBloom().frame(width: 62, height: 62) }
                else { Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(.pink.gradient) }
            }
            .frame(width: 186, height: 186)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "\(today.breaks) of \(prefs.data.breakGoal) breaks, \(today.water) of \(prefs.data.waterGoal) glasses of water, \(Int(today.mindfulSeconds / 60)) of \(prefs.data.mindfulGoalMinutes) mindful minutes"))
            .accessibilityIdentifier("notch-health-rings")

            VStack(spacing: 8) {
                metricRow(symbol: "figure.walk", tint: .pink, title: String(localized: "Breaks"),
                          value: "\(today.breaks)/\(prefs.data.breakGoal)", detail: String(localized: "\(prefs.data.breakMinimumMinutes)+ min away counts")) {
                    NotchPillButton(title: String(localized: "Log"), symbol: "plus", tint: .pink, identifier: "notch-health-break") { wellness.addBreak() }
                }
                metricRow(symbol: "drop.fill", tint: .cyan, title: String(localized: "Water"),
                          value: "\(today.water)/\(prefs.data.waterGoal)", detail: String(localized: "glasses")) {
                    HStack(spacing: 4) {
                        NotchIconButton(symbol: "minus", label: String(localized: "Remove a Glass"), size: 24, identifier: "notch-health-water-minus") { wellness.addWater(-1) }
                        NotchPillButton(title: String(localized: "Glass"), symbol: "plus", tint: .cyan, identifier: "notch-health-water") { wellness.addWater() }
                    }
                }
                metricRow(symbol: "wind", tint: .mint, title: String(localized: "Mindful"),
                          value: "\(Int(today.mindfulSeconds / 60))/\(prefs.data.mindfulGoalMinutes)m", detail: mindfulDetail) {
                    if wellness.isMindful {
                        NotchPillButton(title: String(localized: "Stop"), symbol: "stop.fill", tint: .mint, identifier: "notch-health-mindful-stop") { wellness.endMindful(completed: false) }
                    } else {
                        HStack(spacing: 4) {
                            ForEach([1, 3, 5], id: \.self) { minutes in
                                NotchPillButton(title: "\(minutes)m", tint: .mint, identifier: "notch-health-breathe-\(minutes)") { wellness.startMindful(minutes: minutes) }
                            }
                        }
                    }
                }
                eyeBreakRow
            }
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
    }

    private var mindfulDetail: String {
        guard let ends = wellness.mindfulEndsAt else { return String(localized: "breathing sessions") }
        return String(localized: "\(NotchFormat.clock(ends.timeIntervalSinceNow)) left · breathe with the circle")
    }

    private func ring(_ progress: Double, tint: Color, diameter: CGFloat) -> some View {
        NotchRing(progress: progress, tint: tint, lineWidth: 16) { EmptyView() }
            .frame(width: diameter - 16, height: diameter - 16)
    }

    private func metricRow<Accessory: View>(symbol: String, tint: Color, title: String, value: String, detail: String,
                                            @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    Text(value).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(tint).monospacedDigit()
                }
                Text(detail).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 4)
            accessory()
        }
        .padding(.horizontal, 10).frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private var eyeBreakRow: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack(spacing: 10) {
                Image(systemName: "eye").font(.system(size: 14, weight: .semibold)).foregroundStyle(.teal).frame(width: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Eye breaks · 20-20-20").font(.system(size: 12.5, weight: .semibold))
                    Text(prefs.data.eyeBreaksEnabled
                         ? String(localized: "Next in \(NotchFormat.duration(wellness.nextEyeBreak)) of screen time · \(wellness.today.eyeBreaksTaken) taken today")
                         : String(localized: "Off"))
                        .font(.system(size: 10)).foregroundStyle(.primary.opacity(0.5)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(get: { prefs.data.eyeBreaksEnabled }, set: { prefs.data.eyeBreaksEnabled = $0 }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .accessibilityLabel(String(localized: "Eye breaks"))
                    .accessibilityIdentifier("notch-health-eye-toggle")
                NotchPillButton(title: String(localized: "Now"), symbol: "eye", tint: .teal, identifier: "notch-health-eye-now") {
                    NotchController.shared.collapse()
                    EyeBreakOverlay.shared.show(seconds: prefs.data.eyeBreakSeconds)
                }
            }
            .padding(.horizontal, 10).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
    }
}

/// Grows over four seconds and shrinks over six: breathe in as it grows, out as it shrinks.
private struct BreathingBloom: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10)
            let scale = t < 4 ? 0.45 + 0.55 * easeInOut(t / 4) : 1 - 0.55 * easeInOut((t - 4) / 6)
            ZStack {
                ForEach(0..<6, id: \.self) { index in
                    Circle().fill(Color.mint.opacity(0.35))
                        .frame(width: 34, height: 34)
                        .offset(x: 14 * scale)
                        .rotationEffect(.degrees(Double(index) * 60 + t * 6))
                }
            }
            .scaleEffect(scale)
        }
        .accessibilityHidden(true)
    }

    private func easeInOut(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
}
