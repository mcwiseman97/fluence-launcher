import AppKit
import SwiftUI

// MARK: - The conversation panel

/// Opens and closes the Jarvis panel.
@MainActor
final class JarvisController {
    static let shared = JarvisController()
    private var panel: TextActionsPanel?

    var isOpen: Bool { panel != nil }

    /// The shortcut and the launcher entry: the pet's box in mini mode, the window otherwise.
    func toggle() {
        if JarvisMode.current == .mini { JarvisMini.shared.focus(); return }
        isOpen ? close() : open()
    }

    func openWindow() { open() }

    func open() {
        guard panel == nil else { panel?.makeKeyAndOrderFront(nil); return }
        ShortcutsLibrary.shared.refresh()
        let panel = TextActionsPanel(canBecomeKey: true)
        let host = NSHostingView(rootView: JarvisView(close: { [weak self] in self?.close() }))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 560)
        panel.contentView = host
        panel.setContentSize(NSSize(width: 500, height: 560))
        panel.level = .floating
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        if let character = JarvisCharacter.shared.frame {
            // Beside the character when it is out, so it feels like it is talking.
            var x = character.minX - 500 - 12
            if x < visible.minX + 8 { x = character.maxX + 12 }
            panel.setFrameOrigin(NSPoint(x: min(max(x, visible.minX + 8), visible.maxX - 508),
                                         y: min(max(character.minY, visible.minY + 8), visible.maxY - 568)))
        } else {
            panel.setFrameOrigin(NSPoint(x: visible.maxX - 520, y: visible.minY + 24))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

struct JarvisView: View {
    let close: () -> Void
    @State private var agent = JarvisAgent.shared
    @State private var library = ShortcutsLibrary.shared
    @FocusState private var focused: Bool
    @State private var autoSendTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if agent.lines.isEmpty { hint }
                        ForEach(agent.lines) { line in row(line).id(line.id) }
                    }
                    .padding(.horizontal, 4)
                }
                .scrollIndicators(.never)
                .onChange(of: agent.lines.count) { _, _ in
                    if let last = agent.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if let confirmation = agent.confirmation { confirmCard(confirmation) }
            inputBar
        }
        .padding(14)
        .frame(width: 500, height: 560)
        .background { FrostedSurface(cornerRadius: 26) }
        .preferredColorScheme(.dark)
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Jarvis")
    }

    private var header: some View {
        HStack(spacing: 10) {
            JarvisFace(state: agent.state, dancing: false).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text("Jarvis").font(.system(size: 15, weight: .semibold))
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if agent.isBusy || agent.state == .speaking {
                Button("Stop") { agent.stop() }.controlSize(.small).accessibilityIdentifier("jarvis-stop")
            }
            Button { agent.clear() } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).help("Clear the conversation").accessibilityLabel("Clear the conversation")
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
        }
    }

    private var statusText: String {
        switch agent.state {
        case .idle: "Ready"
        case .listening: "Listening through Superwhisper"
        case .thinking: "Thinking…"
        case .acting: "Working on it…"
        case .speaking: "Speaking"
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ask me to do things on your Mac.").font(.system(size: 14, weight: .medium))
            Text("“Set a 20 minute timer for the laundry”\n“Remind me to call Sam tomorrow at 3”\n“Open the Figma file I used yesterday”\n“What's on my calendar today?”\n“Put this window on the left half”")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Text("Anything that changes or removes things asks you first, and dangerous commands never run.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ line: JarvisLine) -> some View {
        switch line.kind {
        case .you:
            Text(line.text).font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .jarvis:
            Text(line.text).font(.system(size: 13)).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .action:
            Label(line.text, systemImage: "bolt.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.leading, 6)
        case .result:
            Text(line.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(5)
                .padding(.leading, 22)
        case .problem:
            Label(line.text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.orange)
                .padding(.leading, 6)
        }
    }

    private func confirmCard(_ confirmation: JarvisConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Allow this?", systemImage: "hand.raised.fill").font(.system(size: 13, weight: .semibold))
            Text(confirmation.title).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).lineLimit(6)
            Text(confirmation.reason).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Allow") { agent.answerConfirmation(true) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("jarvis-allow")
                Button("Don't") { agent.answerConfirmation(false) }
                    .accessibilityIdentifier("jarvis-deny")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.7), lineWidth: 1.2))
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Ask Jarvis…", text: $agent.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...4)
                .focused($focused)
                .onSubmit { agent.submit() }
                .disabled(agent.confirmation != nil)
                .accessibilityIdentifier("jarvis-input")
            if agent.dictationShortcut != nil {
                Button { agent.toggleDictation(); focused = true } label: {
                    Image(systemName: agent.state == .listening ? "mic.fill" : "mic")
                        .foregroundStyle(agent.state == .listening ? Color.red : Color.primary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help("Dictate with Superwhisper")
                .accessibilityLabel("Dictate with Superwhisper")
                .accessibilityIdentifier("jarvis-mic")
            }
            Button { agent.submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)) }
                .buttonStyle(.plain)
                .disabled(agent.draft.trimmingCharacters(in: .whitespaces).isEmpty || agent.isBusy)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("jarvis-send")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        // After dictating, send by itself once the words stop arriving.
        .onChange(of: agent.draft) { _, _ in
            autoSendTask?.cancel()
            guard UserDefaults.standard.bool(forKey: JarvisAgent.autoSendKey), agent.state == .listening || agent.dictationShortcut != nil,
                  agent.state == .listening else { return }
            autoSendTask = Task {
                try? await Task.sleep(for: .milliseconds(1600))
                guard !Task.isCancelled, !agent.draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                agent.submit()
            }
        }
    }
}

// MARK: - The character

/// Pennywise, the dancing clown: pale face, red hair tufts and forehead streak, a wide smile, a ruffled collar and
/// orange buttons. It bobs and blinks, widens its eyes while listening, floats a red balloon while thinking, moves
/// its mouth when it speaks and sways when music is playing.
struct JarvisFace: View {
    let state: JarvisState
    let dancing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let w = size.width, h = size.height
                let bob = sin(t * (dancing ? 6 : 1.4)) * (dancing ? 0.05 : 0.02) * h
                let sway = dancing ? sin(t * 3) * 0.12 : (state == .thinking ? sin(t * 1.1) * 0.04 : 0)
                var ctx = context
                ctx.translateBy(x: w / 2, y: h * 0.55 + bob)
                ctx.rotate(by: .radians(sway))
                ctx.translateBy(x: -w / 2, y: -h * 0.55)

                let skin = Color(red: 0.97, green: 0.95, blue: 0.90)
                let shade = Color(red: 0.85, green: 0.82, blue: 0.76)
                let red = Color(red: 0.78, green: 0.10, blue: 0.12)
                let hair = Color(red: 0.84, green: 0.22, blue: 0.10)
                let ink = Color(red: 0.10, green: 0.06, blue: 0.08)
                let silver = Color(red: 0.90, green: 0.92, blue: 0.95)
                let orange = Color(red: 0.98, green: 0.55, blue: 0.10)

                // A red balloon rises beside the head while it thinks.
                if state == .thinking || state == .acting {
                    let rise = (sin(t * 2) + 1) / 2 * 0.04
                    let balloon = Path(ellipseIn: CGRect(x: w * 0.74, y: h * (0.02 - rise), width: w * 0.20, height: h * 0.25))
                    ctx.fill(balloon, with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.35, blue: 0.3), red]),
                                                            startPoint: CGPoint(x: w * 0.78, y: h * 0.04), endPoint: CGPoint(x: w * 0.9, y: h * 0.28)))
                    var string = Path()
                    string.move(to: CGPoint(x: w * 0.84, y: h * (0.27 - rise)))
                    string.addQuadCurve(to: CGPoint(x: w * 0.70, y: h * 0.55), control: CGPoint(x: w * 0.92, y: h * 0.42))
                    ctx.stroke(string, with: .color(.white.opacity(0.7)), lineWidth: 1)
                }

                // Hair tufts either side of the bald dome.
                for side in [-1.0, 1.0] {
                    for (dx, dy, r) in [(0.30, 0.20, 0.13), (0.37, 0.30, 0.12), (0.33, 0.40, 0.11), (0.38, 0.12, 0.09)] {
                        let cx = w * (0.5 + side * dx), cy = h * dy + h * 0.10
                        ctx.fill(Path(ellipseIn: CGRect(x: cx - w * r, y: cy - w * r, width: w * r * 2, height: w * r * 2)), with: .color(hair))
                    }
                }
                // Head
                let head = Path(ellipseIn: CGRect(x: w * 0.22, y: h * 0.14, width: w * 0.56, height: h * 0.62))
                ctx.fill(head, with: .radialGradient(Gradient(colors: [skin, shade]), center: CGPoint(x: w * 0.45, y: h * 0.35),
                                                     startRadius: 2, endRadius: w * 0.5))
                ctx.stroke(head, with: .color(.black.opacity(0.18)), lineWidth: 1)

                // Forehead streak and the lines running from each eye.
                let eyeY = h * 0.40
                let widen = state == .listening ? 1.25 : 1.0
                for side in [-1.0, 1.0] {
                    var line = Path()
                    line.move(to: CGPoint(x: w * (0.5 + side * 0.13), y: eyeY))
                    line.addQuadCurve(to: CGPoint(x: w * (0.5 + side * 0.06), y: h * 0.17),
                                      control: CGPoint(x: w * (0.5 + side * 0.20), y: h * 0.26))
                    ctx.stroke(line, with: .color(red), style: StrokeStyle(lineWidth: w * 0.035, lineCap: .round))
                    // Eye
                    let blink = (Int(t) % 5 == 0) && (t - floor(t)) < 0.12
                    let eyeW = w * 0.13 * widen, eyeH = blink ? h * 0.012 : h * 0.085 * widen
                    let eyeRect = CGRect(x: w * (0.5 + side * 0.13) - eyeW / 2, y: eyeY - eyeH / 2, width: eyeW, height: eyeH)
                    ctx.fill(Path(ellipseIn: eyeRect), with: .color(Color(red: 0.98, green: 0.82, blue: 0.30)))
                    ctx.stroke(Path(ellipseIn: eyeRect), with: .color(ink), lineWidth: 1.2)
                    if !blink {
                        let look = state == .thinking ? -0.012 * h : 0
                        let pupil = Path(ellipseIn: CGRect(x: eyeRect.midX - w * 0.018, y: eyeRect.midY - w * 0.018 + look, width: w * 0.036, height: w * 0.036))
                        ctx.fill(pupil, with: .color(ink))
                    }
                }
                // Nose
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.5 - w * 0.04, y: h * 0.48, width: w * 0.08, height: w * 0.08)), with: .color(red))

                // Smile
                let mouthY = h * 0.60
                let open = state == .speaking ? (sin(t * 14) + 1) / 2 : (dancing ? 0.35 : 0.1)
                var mouth = Path()
                mouth.move(to: CGPoint(x: w * 0.33, y: mouthY - h * 0.02))
                mouth.addQuadCurve(to: CGPoint(x: w * 0.67, y: mouthY - h * 0.02), control: CGPoint(x: w * 0.5, y: mouthY + h * (0.07 + 0.08 * open)))
                mouth.addQuadCurve(to: CGPoint(x: w * 0.33, y: mouthY - h * 0.02), control: CGPoint(x: w * 0.5, y: mouthY - h * 0.01))
                ctx.fill(mouth, with: .color(open > 0.2 ? ink : red))
                ctx.stroke(mouth, with: .color(red), style: StrokeStyle(lineWidth: w * 0.03, lineJoin: .round))
                if open > 0.2 {
                    var teeth = Path()
                    teeth.move(to: CGPoint(x: w * 0.40, y: mouthY + h * 0.005))
                    teeth.addLine(to: CGPoint(x: w * 0.60, y: mouthY + h * 0.005))
                    ctx.stroke(teeth, with: .color(.white.opacity(0.9)), lineWidth: w * 0.025)
                }

                // Ruffled collar with orange buttons.
                let collarY = h * 0.80
                for i in 0..<9 {
                    let cx = w * (0.18 + Double(i) * 0.0825)
                    let wobble = sin(t * (dancing ? 6 : 1.4) + Double(i) * 0.7) * h * (dancing ? 0.012 : 0.004)
                    let ruff = Path(ellipseIn: CGRect(x: cx - w * 0.07, y: collarY - h * 0.06 + wobble, width: w * 0.14, height: h * 0.14))
                    ctx.fill(ruff, with: .color(silver))
                    ctx.stroke(ruff, with: .color(.black.opacity(0.15)), lineWidth: 0.8)
                }
                for (i, y) in [0.84, 0.92].enumerated() {
                    ctx.fill(Path(ellipseIn: CGRect(x: w * 0.5 - w * 0.035, y: h * y - w * 0.035 + (i == 0 ? 0 : 0), width: w * 0.07, height: w * 0.07)),
                             with: .color(orange))
                }
            }
        }
    }
}

/// The floating character itself: draggable, and a click opens Jarvis.
@MainActor
final class JarvisCharacter {
    static let shared = JarvisCharacter()
    private var panel: NSPanel?
    private static let originKey = "jarvisCharacterOrigin"

    var frame: NSRect? { panel?.frame }
    var isShown: Bool { panel != nil }

    func sync() {
        let wanted = UserDefaults.standard.bool(forKey: JarvisAgent.characterKey) && JarvisMode.current == .window
        if wanted, panel == nil { show() } else if !wanted, panel != nil { hide() }
    }

    private func show() {
        let size = NSSize(width: 112, height: 112)
        let panel = CharacterPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: CharacterView())
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let screen = NSScreen.main ?? NSScreen.screens[0]
        var origin = NSPoint(x: screen.visibleFrame.maxX - size.width - 24, y: screen.visibleFrame.minY + 80)
        if let saved = UserDefaults.standard.array(forKey: Self.originKey) as? [Double], saved.count == 2 {
            let candidate = NSPoint(x: saved[0], y: saved[1])
            if NSScreen.screens.contains(where: { $0.frame.contains(candidate) }) { origin = candidate }
        }
        panel.setFrameOrigin(origin)
        panel.onMoved = { frame in
            UserDefaults.standard.set([Double(frame.origin.x), Double(frame.origin.y)], forKey: JarvisCharacter.originKey)
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class CharacterPanel: NSPanel {
    var onMoved: ((NSRect) -> Void)?
    private var downPoint: NSPoint?

    override var canBecomeKey: Bool { false }

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let up = NSEvent.mouseLocation
        if let down = downPoint, hypot(up.x - down.x, up.y - down.y) < 4 {
            MainActor.assumeIsolated { JarvisController.shared.toggle() }
        } else {
            onMoved?(frame)
        }
        downPoint = nil
    }
}

private struct CharacterView: View {
    @State private var agent = JarvisAgent.shared
    @State private var lofi = LofiPlayer.shared

    var body: some View {
        JarvisFace(state: agent.state, dancing: lofi.isPlaying && agent.state == .idle)
            .padding(6)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            .contentShape(Rectangle())
            .help("Jarvis")
            .accessibilityLabel("Jarvis")
            .accessibilityIdentifier("jarvis-character")
    }
}
