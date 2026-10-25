import AppKit
import SwiftUI

/// Jarvis as a pet on the desktop: Pennywise sits on the screen with a small bar under him. Pencil to type,
/// waveform to dictate with Superwhisper, chevron for the full window. Answers appear in a speech bubble above.
enum JarvisMode: String {
    case window, mini

    static var current: JarvisMode {
        JarvisMode(rawValue: UserDefaults.standard.string(forKey: "jarvisMode") ?? "") ?? .window
    }
}

@MainActor
@Observable
final class JarvisMiniState {
    static let shared = JarvisMiniState()
    var composing = false {
        didSet { if composing, !oldValue { JarvisMini.shared.makeKey() } }
    }
    /// The last answer shown in the bubble, until it is dismissed or times out.
    var bubble: String?
    var focusToken = 0
}

@MainActor
final class JarvisMini {
    static let shared = JarvisMini()
    static let visibleKey = "jarvisMiniVisible"
    private static let originKey = "jarvisMiniOrigin"
    private var panel: MiniPanel?

    var isShown: Bool { panel != nil }
    var wantsToShow: Bool {
        JarvisMode.current == .mini && (UserDefaults.standard.object(forKey: Self.visibleKey) as? Bool ?? true)
    }

    /// Shows or hides the pet to match the mode and the visibility switch.
    func sync() {
        if wantsToShow, panel == nil { show() } else if !wantsToShow, panel != nil { hide() }
    }

    /// The shortcut: bring the pet up and put the cursor in its box.
    func focus() {
        UserDefaults.standard.set(true, forKey: Self.visibleKey)
        if panel == nil { show() }
        guard let panel else { return }
        JarvisMiniState.shared.composing = true
        JarvisMiniState.shared.focusToken += 1
        panel.makeKeyAndOrderFront(nil)
    }

    /// Typing needs the pet's panel to take the keys, without bringing Fluence's other windows forward.
    func makeKey() {
        guard let panel else { return }
        DispatchQueue.main.async { panel.makeKeyAndOrderFront(nil) }
    }

    func hideForNow() {
        UserDefaults.standard.set(false, forKey: Self.visibleKey)
        hide()
    }

    private func show() {
        let size = NSSize(width: 320, height: 470)
        let panel = MiniPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: MiniView())
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let screen = NSScreen.main ?? NSScreen.screens[0]
        var origin = NSPoint(x: screen.dockClearFrame.maxX - size.width - 12, y: screen.dockClearFrame.minY + 12)
        if let saved = UserDefaults.standard.array(forKey: Self.originKey) as? [Double], saved.count == 2 {
            let candidate = NSPoint(x: saved[0], y: saved[1])
            if NSScreen.screens.contains(where: { $0.frame.contains(NSPoint(x: candidate.x + 40, y: candidate.y + 40)) }) { origin = candidate }
        }
        panel.setFrameOrigin(origin)
        panel.onMoved = { frame in
            UserDefaults.standard.set([Double(frame.origin.x), Double(frame.origin.y)], forKey: JarvisMini.originKey)
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        JarvisMiniState.shared.composing = false
    }
}

private final class MiniPanel: NSPanel {
    var onMoved: ((NSRect) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }


    // Dragging is handled here, so it works wherever the pointer goes down (the character, the bar, the margins)
    // except in a text field, where a drag selects text.
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var isDragging = false
    private var startedInTextField = false

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragStart = (NSEvent.mouseLocation, frame.origin)
            isDragging = false
            let hit = contentView?.hitTest(event.locationInWindow)
            startedInTextField = sequence(first: hit, next: { $0?.superview }).contains { $0 is NSTextField || $0 is NSTextView }
        case .leftMouseDragged:
            if let start = dragStart, !startedInTextField {
                let mouse = NSEvent.mouseLocation
                if isDragging || hypot(mouse.x - start.mouse.x, mouse.y - start.mouse.y) > 3 {
                    isDragging = true
                    setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
                    return
                }
            }
        case .leftMouseUp:
            dragStart = nil
            startedInTextField = false
        default: break
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated {
            if JarvisMiniState.shared.composing { JarvisMiniState.shared.composing = false } else { JarvisMiniState.shared.bubble = nil }
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onMoved?(frame)
    }
}

private struct MiniView: View {
    @State private var agent = JarvisAgent.shared
    @State private var state = JarvisMiniState.shared
    @State private var lofi = LofiPlayer.shared
    @FocusState private var focused: Bool
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            bubble
            pet
            bar
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(width: 320, height: 470, alignment: .bottom)
        .preferredColorScheme(.dark)
        .onChange(of: state.focusToken) { _, _ in focused = true }
        .onChange(of: state.composing) { _, on in if on { focused = true } }
        .onChange(of: agent.lines.last?.id) { _, _ in noteNewLine() }
    }

    // MARK: Speech bubble

    @ViewBuilder private var bubble: some View {
        if let confirmation = agent.confirmation {
            VStack(alignment: .leading, spacing: 8) {
                Label("Allow this?", systemImage: "hand.raised.fill").font(.system(size: 12, weight: .semibold))
                Text(confirmation.title).font(.system(size: 11, design: .monospaced)).lineLimit(5).textSelection(.enabled)
                HStack {
                    Button("Allow") { agent.answerConfirmation(true) }.buttonStyle(.borderedProminent).controlSize(.small)
                    Button("Don't") { agent.answerConfirmation(false) }.controlSize(.small)
                }
            }
            .bubbleStyle(tint: .orange)
        } else if agent.isBusy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(agent.state == .acting ? "On it…" : "Thinking…").font(.system(size: 12))
            }
            .bubbleStyle(tint: nil)
        } else if agent.state == .speaking {
            Button { agent.stop() } label: { Label("Stop speaking", systemImage: "stop.fill").font(.system(size: 12)) }
                .buttonStyle(.plain).bubbleStyle(tint: nil).accessibilityIdentifier("mini-stop-speaking")
        } else if let text = state.bubble {
            ScrollView {
                Text(text).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            .bubbleStyle(tint: nil)
            .onTapGesture { state.bubble = nil }
            .accessibilityIdentifier("mini-bubble")
        }
    }

    private func noteNewLine() {
        guard let line = agent.lines.last else { return }
        switch line.kind {
        case .jarvis where !agent.isBusy || line.text.count > 0:
            state.bubble = line.text
        case .problem:
            state.bubble = line.text
        default: break
        }
        dismissTask?.cancel()
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, agent.confirmation == nil, !agent.isBusy else { return }
            state.bubble = nil
        }
    }

    // MARK: Pet and bar

    private var pet: some View {
        JarvisFace(state: agent.state, dancing: lofi.isPlaying && agent.state == .idle, attention: agent.confirmation != nil)
            .frame(width: 250, height: 250)
            .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            .contentShape(Rectangle())
            .onTapGesture {
                if agent.state == .speaking { agent.stop() } else { state.composing.toggle() }
            }
            .contextMenu {
                Button("Open the full window") { JarvisController.shared.openWindow() }
                Button("Hide Pennywise") { JarvisMini.shared.hideForNow() }
                Button("Use the window instead") {
                    UserDefaults.standard.set("window", forKey: "jarvisMode")
                    JarvisMini.shared.sync()
                    JarvisCharacter.shared.sync()
                }
                Divider()
                Button("Clear the conversation") { agent.clear(); state.bubble = nil }
            }
            .onDrop(of: [.fileURL, .url, .plainText], isTargeted: nil) { providers in
                handleDrop(providers)
            }
            .help("Click to type. Drag to move. Drop a file, link or text on him to ask about it.")
            .accessibilityLabel("Jarvis")
            .accessibilityIdentifier("mini-pet")
    }

    @ViewBuilder private var bar: some View {
        if state.composing {
            HStack(spacing: 8) {
                TextField("Ask Jarvis…", text: $agent.draft)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focused)
                    .onSubmit { send() }
                    .accessibilityIdentifier("mini-input")
                barButton("waveform", "Dictate with Superwhisper", active: agent.state == .listening) { dictate() }
                Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)) }
                    .buttonStyle(.plain)
                    .disabled(agent.draft.trimmingCharacters(in: .whitespaces).isEmpty || agent.isBusy)
                    .accessibilityLabel("Send")
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background { FrostedSurface(cornerRadius: 20) }
        } else {
            HStack(spacing: 0) {
                barButton("square.and.pencil", "Type to Jarvis", active: false) { state.composing = true }
                Divider().frame(height: 16).opacity(0.5)
                barButton("waveform", "Dictate with Superwhisper", active: agent.state == .listening) { dictate() }
                Divider().frame(height: 16).opacity(0.5)
                barButton("chevron.up", "Open the full window", active: false) { JarvisController.shared.openWindow() }
            }
            .padding(.horizontal, 6).frame(height: 36)
            .background { FrostedSurface(cornerRadius: 18) }
        }
    }

    private func barButton(_ symbol: String, _ label: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.red : Color.primary)
                .frame(width: 44, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// A file, link or text dropped on Pennywise goes into his box with a question to finish.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        func put(_ text: String) {
            DispatchQueue.main.async {
                state.composing = true
                agent.draft = text
            }
        }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                if url.isFileURL { put("About this file: \(url.path). Please ") }
                else { put("About this page: \(url.absoluteString). Please ") }
            }
            return true
        }
        if provider.canLoadObject(ofClass: String.self) {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                guard let text else { return }
                put("About this text: “\(String(text.prefix(1500)))”. Please ")
            }
            return true
        }
        return false
    }

    private func send() {
        guard !agent.draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        state.bubble = nil
        agent.submit()
    }

    /// Opens the box, then starts Superwhisper so what it types lands there.
    private func dictate() {
        state.composing = true
        focused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { agent.toggleDictation() }
    }
}

private extension View {
    func bubbleStyle(tint: Color?) -> some View {
        self
            .padding(12)
            .frame(maxWidth: 290, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill((tint ?? Color.white).opacity(tint == nil ? 0.04 : 0.16)))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder((tint ?? Color.white).opacity(tint == nil ? 0.22 : 0.7), lineWidth: 1))
            }
    }
}
