import AppKit
import SwiftUI

// MARK: - The conversation panel

/// Opens and closes the Jarvis panel.
@MainActor
final class JarvisController {
    static let shared = JarvisController()
    private var panel: TextActionsPanel?

    var isOpen: Bool { panel != nil }

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard panel == nil else { panel?.makeKeyAndOrderFront(nil); return }
        ShortcutsLibrary.shared.refresh()
        let panel = TextActionsPanel(canBecomeKey: true)
        let host = NSHostingView(rootView: JarvisView(close: { [weak self] in self?.close() }))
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

/// A small friend who lives on the desktop: it idles, listens, thinks, talks and dances when music plays.
struct JarvisFace: View {
    let state: JarvisState
    let dancing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let w = size.width, h = size.height
                let bob = sin(t * (dancing ? 6 : 1.6)) * (dancing ? 0.06 : 0.025) * h
                let sway = dancing ? sin(t * 3) * 0.10 : (state == .thinking ? sin(t * 1.2) * 0.04 : 0)
                var ctx = context
                ctx.translateBy(x: w / 2, y: h / 2 + bob)
                ctx.rotate(by: .radians(sway))
                ctx.translateBy(x: -w / 2, y: -h / 2)

                let amber = Color(red: 0.98, green: 0.72, blue: 0.40)
                let rose = Color(red: 0.86, green: 0.45, blue: 0.52)
                let plum = Color(red: 0.34, green: 0.22, blue: 0.52)

                // Arms
                let armLift = dancing ? sin(t * 6) * 0.28 : (state == .listening ? -0.15 : 0.05)
                for side in [-1.0, 1.0] {
                    var arm = Path()
                    let sx = w * (0.5 + side * 0.34), sy = h * 0.62
                    arm.move(to: CGPoint(x: sx, y: sy))
                    arm.addQuadCurve(to: CGPoint(x: w * (0.5 + side * 0.50), y: h * (0.50 - armLift * side)),
                                     control: CGPoint(x: w * (0.5 + side * 0.48), y: h * 0.68))
                    ctx.stroke(arm, with: .color(plum), style: StrokeStyle(lineWidth: w * 0.07, lineCap: .round))
                }
                // Body
                let body = Path(ellipseIn: CGRect(x: w * 0.14, y: h * 0.18, width: w * 0.72, height: h * 0.70))
                ctx.fill(body, with: .linearGradient(Gradient(colors: [amber, rose, plum]),
                                                     startPoint: CGPoint(x: w * 0.3, y: h * 0.2), endPoint: CGPoint(x: w * 0.7, y: h * 0.9)))
                ctx.stroke(body, with: .color(.white.opacity(0.25)), lineWidth: 1.2)
                // Headphones
                var band = Path()
                band.addArc(center: CGPoint(x: w / 2, y: h * 0.50), radius: w * 0.42, startAngle: .degrees(190), endAngle: .degrees(350), clockwise: false)
                ctx.stroke(band, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: w * 0.045, lineCap: .round))
                for side in [-1.0, 1.0] {
                    let cup = Path(roundedRect: CGRect(x: w * (0.5 + side * 0.42) - w * 0.05, y: h * 0.40, width: w * 0.10, height: h * 0.20), cornerRadius: w * 0.04)
                    ctx.fill(cup, with: .color(.white.opacity(0.95)))
                }
                // Eyes
                let blink = (Int(t * 1.0) % 4 == 0) && (t - floor(t)) < 0.12
                let lookUp = state == .thinking ? -0.04 * h : 0
                let eyeW = w * (state == .listening ? 0.15 : 0.12)
                let eyeH = blink ? h * 0.01 : h * (state == .listening ? 0.17 : 0.13)
                for side in [-1.0, 1.0] {
                    let eye = Path(ellipseIn: CGRect(x: w * (0.5 + side * 0.15) - eyeW / 2, y: h * 0.42 + lookUp, width: eyeW, height: eyeH))
                    ctx.fill(eye, with: .color(Color(red: 0.12, green: 0.08, blue: 0.2)))
                }
                // Mouth
                let mouthY = h * 0.66
                if state == .speaking {
                    let open = (sin(t * 14) + 1) / 2
                    ctx.fill(Path(ellipseIn: CGRect(x: w * 0.44, y: mouthY, width: w * 0.12, height: h * (0.02 + 0.07 * open))),
                             with: .color(Color(red: 0.12, green: 0.08, blue: 0.2)))
                } else {
                    var smile = Path()
                    smile.move(to: CGPoint(x: w * 0.42, y: mouthY))
                    smile.addQuadCurve(to: CGPoint(x: w * 0.58, y: mouthY), control: CGPoint(x: w * 0.5, y: mouthY + h * (dancing ? 0.10 : 0.06)))
                    ctx.stroke(smile, with: .color(Color(red: 0.12, green: 0.08, blue: 0.2)), style: StrokeStyle(lineWidth: w * 0.035, lineCap: .round))
                }
                // Thinking dots
                if state == .thinking || state == .acting {
                    for i in 0..<3 {
                        let phase = (sin(t * 5 - Double(i) * 0.9) + 1) / 2
                        let dot = Path(ellipseIn: CGRect(x: w * (0.36 + Double(i) * 0.14), y: h * (0.06 - phase * 0.04), width: w * 0.07, height: w * 0.07))
                        ctx.fill(dot, with: .color(.white.opacity(0.5 + 0.5 * phase)))
                    }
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
        let wanted = UserDefaults.standard.bool(forKey: JarvisAgent.characterKey)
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
