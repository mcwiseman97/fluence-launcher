import AppKit
import SwiftUI

/// A window over a whole screen, above everything including the menu bar, for the moments the notch takes over:
/// the eye break and the end of a Pomodoro.
final class FullScreenOverlayPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(screen: NSScreen, rootView: some View) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 0
        sharingType = NotchPreferences.shared.excludesFromCapture ? .none : .readOnly
        let host = NSHostingView(rootView: rootView.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func fadeIn() {
        orderFrontRegardless()
        makeKey()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; animator().alphaValue = 1 }
    }

    func fadeOut() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated { self.orderOut(nil) }
        })
    }
}

// MARK: - Eye break

@MainActor
@Observable
final class EyeBreakOverlay {
    static let shared = EyeBreakOverlay()

    private(set) var isShowing = false
    private(set) var endsAt = Date()
    private(set) var length: Double = 20
    @ObservationIgnored private var panels: [FullScreenOverlayPanel] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func show(seconds: Int) {
        guard !isShowing else { return }
        isShowing = true
        length = Double(seconds)
        endsAt = Date().addingTimeInterval(length)
        panels = NSScreen.screens.map { screen in
            let panel = FullScreenOverlayPanel(screen: screen, rootView: EyeBreakView())
            panel.onEscape = { EyeBreakOverlay.shared.finish(taken: false) }
            panel.setAccessibilityIdentifier("notch-eye-break")
            return panel
        }
        panels.forEach { $0.fadeIn() }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(taken: true)
        }
    }

    func finish(taken: Bool) {
        guard isShowing else { return }
        task?.cancel()
        isShowing = false
        if taken { NSSound(named: "Tink")?.play() }
        WellnessStore.shared.eyeBreakFinished(taken: taken)
        panels.forEach { $0.fadeOut() }
        let closing = panels
        panels = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { closing.forEach { $0.close() } }
    }

    func snooze() {
        WellnessStore.shared.snoozeEyeBreak(minutes: 5)
        task?.cancel()
        isShowing = false
        panels.forEach { $0.fadeOut() }
        let closing = panels
        panels = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { closing.forEach { $0.close() } }
    }
}

private struct EyeBreakView: View {
    private let overlay = EyeBreakOverlay.shared
    @State private var appeared = false

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.55)).background(.ultraThinMaterial)
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let left = max(overlay.endsAt.timeIntervalSince(context.date), 0)
                VStack(spacing: 28) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.12), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: overlay.length > 0 ? left / overlay.length : 0)
                            .stroke(AngularGradient(colors: [.cyan, .mint, .cyan], center: .center),
                                    style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 2) {
                            Image(systemName: "eye").font(.system(size: 30, weight: .medium)).foregroundStyle(.cyan)
                            Text("\(Int(left.rounded(.up)))")
                                .font(.system(size: 54, weight: .semibold, design: .rounded)).monospacedDigit()
                                .contentTransition(.numericText(countsDown: true))
                        }
                    }
                    .frame(width: 190, height: 190)
                    .scaleEffect(appeared ? 1 : 0.85)
                    VStack(spacing: 8) {
                        Text("Rest your eyes").font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("Look at something about twenty feet away until the ring runs out.")
                            .font(.title3).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                    }
                    HStack(spacing: 12) {
                        Button { overlay.snooze() } label: { Label("Snooze 5 Minutes", systemImage: "moon.zzz") }
                            .accessibilityIdentifier("eye-break-snooze")
                        Button { overlay.finish(taken: false) } label: { Label("Skip", systemImage: "forward.end") }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("eye-break-skip")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
                .foregroundStyle(.white)
            }
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) { appeared = true } }
    }
}

// MARK: - Pomodoro finished

@MainActor
@Observable
final class PomodoroOverlay {
    static let shared = PomodoroOverlay()

    private(set) var finished = PomodoroEngine.Phase.work
    private(set) var next = PomodoroEngine.Phase.shortBreak
    @ObservationIgnored private var panels: [FullScreenOverlayPanel] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func show(finished: PomodoroEngine.Phase, next: PomodoroEngine.Phase) {
        dismiss(immediately: true)
        self.finished = finished
        self.next = next
        panels = NSScreen.screens.map { screen in
            let panel = FullScreenOverlayPanel(screen: screen, rootView: PomodoroFinishedView())
            panel.onEscape = { PomodoroOverlay.shared.dismiss() }
            panel.setAccessibilityIdentifier("notch-pomodoro-overlay")
            return panel
        }
        panels.forEach { $0.fadeIn() }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss(immediately: Bool = false) {
        task?.cancel()
        let closing = panels
        panels = []
        PomodoroEngine.shared.justFinished = nil
        if immediately { closing.forEach { $0.close() }; return }
        closing.forEach { $0.fadeOut() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { closing.forEach { $0.close() } }
    }
}

private struct PomodoroFinishedView: View {
    private let overlay = PomodoroOverlay.shared
    private let engine = PomodoroEngine.shared
    @State private var burst = false

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.45))
                .contentShape(Rectangle())
                .onTapGesture { overlay.dismiss() }
            VStack(spacing: 22) {
                ZStack {
                    ForEach(0..<12, id: \.self) { index in
                        Capsule().fill(Color.tomato.opacity(0.8))
                            .frame(width: 4, height: 18)
                            .offset(y: burst ? -118 : -70)
                            .rotationEffect(.degrees(Double(index) * 30))
                            .opacity(burst ? 0 : 1)
                    }
                    Circle().fill(Color.tomato.gradient).frame(width: 150, height: 150)
                        .shadow(color: .tomato.opacity(0.6), radius: 30)
                    Image(systemName: overlay.finished == .work ? "checkmark" : "bell.fill")
                        .font(.system(size: 60, weight: .bold)).foregroundStyle(.white)
                        .symbolEffect(.bounce, value: burst)
                }
                VStack(spacing: 6) {
                    Text(overlay.finished == .work ? "Focus session complete" : "Break's over")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text(subtitle).font(.title3).foregroundStyle(.white.opacity(0.75))
                }
                HStack(spacing: 12) {
                    if !(engine.isRunning && engine.phase == overlay.next) {
                        Button { engine.start(overlay.next); overlay.dismiss() } label: {
                            Label(String(localized: "Start \(overlay.next.title)"), systemImage: "play.fill")
                        }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("pomodoro-overlay-start")
                    }
                    Button { overlay.dismiss() } label: { Text("Dismiss") }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("pomodoro-overlay-dismiss")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
            .foregroundStyle(.white)
            .padding(44)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.easeOut(duration: 0.9)) { burst = true } }
    }

    private var subtitle: String {
        let done = engine.todayFocusCount
        let nextStarted = engine.isRunning && engine.phase == overlay.next
        if overlay.finished == .work {
            return nextStarted ? String(localized: "\(overlay.next.title) started. \(done) focus sessions today.")
                                    : String(localized: "\(done) focus sessions today. Take a breather.")
        }
        return nextStarted ? String(localized: "Focus started. You've got this.") : String(localized: "Ready when you are.")
    }
}
