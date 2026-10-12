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
            JarvisAvatar().frame(width: 36, height: 36)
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

/// The frames of Pennywise: standing (idle), eight head turns, and a dance loop. Loaded once, kept for the session.
@MainActor
enum PennywiseFrames {
    static let idle: [NSImage] = load("idle", count: 4)
    static let look: [NSImage] = load("look", count: 8)
    static let dance: [NSImage] = load("dance", count: 24)

    private static func load(_ prefix: String, count: Int) -> [NSImage] {
        (0..<count).compactMap { index in
            let name = "\(prefix)\(String(format: "%02d", index))"
            guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Pennywise") else { return nil }
            return NSImage(contentsOf: url)
        }
    }

    /// Which head-turn frame faces a point at `angle` degrees (0 is to the right, 90 is up).
    static func lookIndex(angle: Double) -> Int {
        var a = angle
        while a > 180 { a -= 360 }
        while a <= -180 { a += 360 }
        switch a {
        case 65...115: return 0            // up
        case 20..<65: return 5             // up and to the right
        case -20..<20: return 3            // right
        case -75..<(-20): return 7         // down and to the right
        case -115..<(-75): return 1        // down
        case -160..<(-115): return 6       // down and to the left
        case 115..<160: return 4           // up and to the left
        default: return 2                  // left
        }
    }
}

/// Finds the window a view sits in, so the sprite can tell where the pointer is relative to it.
private struct WindowProbe: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { DispatchQueue.main.async { onWindow(view.window) } }
}

/// Pennywise as frames: standing while idle, dancing while Jarvis works, and turning his head toward the pointer
/// when it is near.
struct JarvisFace: View {
    let state: JarvisState
    let dancing: Bool
    @State private var window: NSWindow?
    @State private var lookAngle: Double?

    /// How close the pointer has to be, in points, before he notices it.
    private static let attentionRadius: Double = 420

    private var working: Bool { state == .thinking || state == .acting || dancing }

    var body: some View {
        TimelineView(.periodic(from: .now, by: working ? 0.1 : 0.12)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let image = frame(at: t)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(image.size, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // The dance frames are a chunkier drawing, so they are drawn larger to match him standing.
                .scaleEffect(working ? 1.7 : 1, anchor: .bottom)
                .onChange(of: timeline.date) { _, _ in updateLook() }
        }
        .background(WindowProbe { window = $0 })
        .accessibilityHidden(true)
    }

    private func frame(at t: Double) -> NSImage {
        if working, !PennywiseFrames.dance.isEmpty {
            // Dance loop at about ten frames a second.
            return PennywiseFrames.dance[Int(t * 10) % PennywiseFrames.dance.count]
        }
        if let angle = lookAngle, PennywiseFrames.look.indices.contains(PennywiseFrames.lookIndex(angle: angle)) {
            return PennywiseFrames.look[PennywiseFrames.lookIndex(angle: angle)]
        }
        let idle = PennywiseFrames.idle
        guard !idle.isEmpty else { return NSImage() }
        // Breathing: forward and back through the standing frames.
        let order = [0, 1, 2, 3, 2, 1]
        return idle[order[Int(t * 1.6) % order.count] % idle.count]
    }

    private func updateLook() {
        guard !working, let window else { lookAngle = nil; return }
        let mouse = NSEvent.mouseLocation
        let frame = window.frame
        // The head is in the upper part of the window.
        let head = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.72)
        let dx = Double(mouse.x - head.x), dy = Double(mouse.y - head.y)
        let distance = hypot(dx, dy)
        if distance < Self.attentionRadius, distance > 12 {
            lookAngle = atan2(dy, dx) * 180 / .pi
        } else {
            lookAngle = nil
        }
    }
}

/// Just the head and shoulders, for small places.
struct JarvisAvatar: View {
    var body: some View {
        if let image = PennywiseFrames.idle.first {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 36, alignment: .top)
                .clipShape(Circle())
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
        let size = NSSize(width: 170, height: 260)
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
