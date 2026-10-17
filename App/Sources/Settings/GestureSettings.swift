import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Draws a stored gesture small, as a reminder of its shape.
private struct GestureThumbnail: View {
    let sample: [CGPoint]
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height) - 8
            Path { path in
                for (index, point) in sample.enumerated() {
                    let place = CGPoint(x: proxy.size.width / 2 + point.x * side, y: proxy.size.height / 2 + point.y * side)
                    if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // A dot where the drawing starts, since direction matters.
            if let first = sample.first {
                Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                    .position(x: proxy.size.width / 2 + first.x * side, y: proxy.size.height / 2 + first.y * side)
            }
        }
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Settings → Gestures: teach a shape by drawing it three times, and choose what it does.
struct GestureSettings: View {
    @State private var store = GestureStore.shared
    @AppStorage(GestureStore.enabledKey) private var enabled = true

    // Training
    @State private var stroke: [CGPoint] = []
    @State private var samples: [[CGPoint]] = []
    @State private var message: String?
    @State private var messageIsProblem = false
    @State private var kind = "app"
    @State private var app: (bundleID: String, path: String, name: String)?
    @State private var toolID = ""
    @State private var systemID = GestureAction.systemCommands[0].rawValue
    @State private var sceneID: UUID?
    @AppStorage(GestureRecognizer.sensitivityKey) private var matchScore = GestureRecognizer.defaultMatchScore
    @State private var tryStroke: [CGPoint] = []
    @State private var tryResult: String?
    @State private var tryMatched = false

    private var tools: [LauncherTool] { ToolRegistry.tools.filter { ToolSettings.shared.isEnabled($0) } }

    var body: some View {
        Form {
            Section {
                Toggle("Draw gestures while holding ⌘", isOn: $enabled)
                    .accessibilityIdentifier("gestures-enabled")
                    .onChange(of: enabled) { GestureService.shared.apply() }
            } footer: {
                Text("Hold ⌘ on its own and draw a shape with the pointer, without pressing a mouse button; let go of ⌘ to run it. A line follows the pointer once you have moved a little, and the name of the match shows before it runs. Pressing any key or mouse button drops the gesture, so ⌘ shortcuts, ⌘-click and ⌘Tab are untouched. A shape that doesn't clearly match does nothing.")
            }

            Section {
                if store.gestures.isEmpty { Text("No gestures yet. Teach one below.").foregroundStyle(.secondary) }
                ForEach(store.gestures) { gesture in
                    HStack(spacing: 12) {
                        GestureThumbnail(sample: gesture.samples[0]).frame(width: 44, height: 44)
                        Label(gesture.action.title, systemImage: gesture.action.symbol)
                        Spacer()
                        Button { store.remove(gesture.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete the gesture for \(gesture.action.title)")
                            .accessibilityIdentifier("gesture-delete-" + gesture.id.uuidString)
                    }
                }
            } header: {
                Text("Your Gestures")
            } footer: {
                Text("The dot marks where each shape starts. The same shape drawn the other way round is a different gesture.")
            }

            if !store.gestures.isEmpty {
                Section {
                    HStack {
                        Text("Stricter").font(.caption).foregroundStyle(.secondary)
                        // The slider runs from strict to forgiving; the score needed runs the other way.
                        Slider(value: Binding(
                            get: { GestureRecognizer.matchScoreRange.upperBound + GestureRecognizer.matchScoreRange.lowerBound - matchScore },
                            set: { matchScore = GestureRecognizer.matchScoreRange.upperBound + GestureRecognizer.matchScoreRange.lowerBound - $0 }
                        ), in: GestureRecognizer.matchScoreRange)
                        .accessibilityLabel("How forgiving matching is")
                        .accessibilityIdentifier("gesture-sensitivity")
                        Text("Looser").font(.caption).foregroundStyle(.secondary)
                        Button("Reset") { matchScore = GestureRecognizer.defaultMatchScore }
                            .disabled(abs(matchScore - GestureRecognizer.defaultMatchScore) < 0.001)
                    }
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05))
                        if tryStroke.isEmpty {
                            Text(tryResult ?? "Draw here to see what a shape matches. Nothing runs.")
                                .foregroundStyle(tryResult == nil ? Color.secondary : (tryMatched ? Color.green : Color.orange))
                                .multilineTextAlignment(.center).padding(.horizontal, 12)
                                .accessibilityIdentifier("gesture-try-result")
                        }
                        Path { path in
                            for (index, point) in tryStroke.enumerated() {
                                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                            }
                        }
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                    .frame(height: 150)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { tryStroke.append($0.location) }
                        .onEnded { _ in finishTry() })
                    .accessibilityLabel("Try-it area")
                    .accessibilityIdentifier("gesture-try")
                } header: {
                    Text("Accuracy")
                } footer: {
                    Text("Matching allows for size, a little tilt, an unsteady hand and a short tail at either end. If a gesture is missed too often, move the slider toward Looser; if shapes run by accident, toward Stricter. The percentage shown is how close the drawing was, and what it needs to reach.")
                }
            }

            Section {
                trainer
            } header: {
                Text("New Gesture")
            } footer: {
                Text("Draw the shape three times, the same way each time. Size and position don't matter.")
            }
        }
        .formStyle(.settingsPage)
        .onAppear {
            if toolID.isEmpty { toolID = tools.first?.id ?? "" }
            if sceneID == nil { sceneID = ScenesModel.shared.scenes.first?.id }
        }
    }

    // MARK: Training

    @ViewBuilder
    private var trainer: some View {
        let needed = GestureStore.samplesNeeded
        VStack(alignment: .leading, spacing: 10) {
            if samples.count < needed {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    if stroke.isEmpty {
                        Text("Press and drag here to draw the shape (\(samples.count + 1) of \(needed))")
                            .foregroundStyle(.secondary)
                    }
                    Path { path in
                        for (index, point) in stroke.enumerated() {
                            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                    }
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
                .frame(height: 190)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { stroke.append($0.location) }
                    .onEnded { _ in finishStroke() })
                .accessibilityLabel("Drawing area")
                .accessibilityIdentifier("gesture-canvas")
            }
            HStack(spacing: 8) {
                ForEach(0..<needed, id: \.self) { index in
                    if samples.indices.contains(index) {
                        GestureThumbnail(sample: samples[index]).frame(width: 44, height: 44)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .frame(width: 44, height: 44)
                    }
                }
                if let message {
                    Label(message, systemImage: messageIsProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(messageIsProblem ? Color.orange : Color.secondary)
                        .accessibilityIdentifier("gesture-message")
                }
                Spacer()
                if !samples.isEmpty {
                    Button("Start Over") { reset() }.accessibilityIdentifier("gesture-reset")
                }
            }
            if samples.count == needed {
                Picker("When drawn", selection: $kind) {
                    Text("Open an app").tag("app")
                    Text("Open a tool").tag("tool")
                    if !ScenesModel.shared.scenes.isEmpty { Text("Start a scene").tag("scene") }
                    Text("Run a system command").tag("system")
                    Divider()
                    Text("Turn Caffeine on or off").tag("caffeine")
                    Text("Switch between the Fluence Dock and the macOS Dock").tag("dock")
                }
                .accessibilityIdentifier("gesture-kind")
                if kind == "app" {
                    LabeledContent("App") {
                        HStack {
                            Text(app?.name ?? "None chosen").foregroundStyle(.secondary)
                            Button("Choose…") { chooseApp() }.accessibilityIdentifier("gesture-choose-app")
                        }
                    }
                } else if kind == "tool" {
                    Picker("Tool", selection: $toolID) {
                        ForEach(tools) { Label($0.title, systemImage: $0.symbol).tag($0.id) }
                    }
                    .accessibilityIdentifier("gesture-tool")
                } else if kind == "system" {
                    Picker("Command", selection: $systemID) {
                        ForEach(GestureAction.systemCommands) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                    }
                    .accessibilityIdentifier("gesture-system")
                    Text("Restart, shut down, log out and empty Trash can't be given to a gesture, so a shape drawn by accident can never run them.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if kind == "scene" {
                    Picker("Scene", selection: $sceneID) {
                        ForEach(ScenesModel.shared.scenes) { Label($0.name, systemImage: $0.symbol).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("gesture-scene")
                }
                HStack {
                    Spacer()
                    Button("Save Gesture") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(pendingAction == nil)
                        .accessibilityIdentifier("gesture-save")
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var pendingAction: GestureAction? {
        switch kind {
        case "app": app.map { .app(bundleID: $0.bundleID, path: $0.path, name: $0.name) }
        case "tool": toolID.isEmpty ? nil : .tool(id: toolID)
        case "system": .system(systemID)
        case "scene": sceneID.map { .scene($0) }
        case "dock": .toggleDock
        default: .toggleCaffeine
        }
    }

    private func finishStroke() {
        let drawn = stroke
        stroke = []
        // The drawing area is small, so less travel is asked for here than on the open screen.
        guard GestureRecognizer.length(drawn) >= 80, let shape = GestureRecognizer.normalize(drawn) else {
            return say("Too short to be a shape. Draw it a little larger.", problem: true)
        }
        if samples.isEmpty {
            if let clash = store.clash(with: shape) {
                return say("Too close to the gesture for “\(clash.action.title)”. Try a more different shape.", problem: true)
            }
        } else if GestureRecognizer.score(shape, against: samples) < GestureRecognizer.defaultMatchScore {
            return say("That one looked different from the first. Draw it the same way again.", problem: true)
        }
        samples.append(shape)
        let left = GestureStore.samplesNeeded - samples.count
        say(left == 0 ? "Got it. Now choose what it does." : "Good. \(left) more.", problem: false)
    }

    private func finishTry() {
        let drawn = tryStroke
        tryStroke = []
        guard GestureRecognizer.length(drawn) >= 80, let shape = GestureRecognizer.normalize(drawn),
              let closest = store.closest(to: shape) else {
            tryMatched = false
            tryResult = "Too short to be a shape."
            return
        }
        let needed = Int((GestureRecognizer.matchScore * 100).rounded()), got = Int((closest.score * 100).rounded())
        tryMatched = store.match(shape)?.id == closest.gesture.id
        tryResult = tryMatched ? "Matches “\(closest.gesture.action.title)” (\(got)%, needs \(needed)%)."
            : "No match. Closest is “\(closest.gesture.action.title)” at \(got)%; it needs \(needed)%."
    }

    private func say(_ text: String, problem: Bool) {
        message = text
        messageIsProblem = problem
    }

    private func reset() {
        samples = []
        stroke = []
        message = nil
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        app = (bundleID, url.path, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    private func save() {
        guard let action = pendingAction, samples.count == GestureStore.samplesNeeded else { return }
        store.add(DrawnGesture(action: action, samples: samples))
        GestureService.shared.apply()
        reset()
        say("Saved. Hold ⌘ and draw it anywhere to try it.", problem: false)
    }
}

extension SettingsPane {
    @MainActor static let gestures = SettingsPane(
        id: "gestures", title: "Gestures", symbol: "scribble.variable", tint: .orange,
        group: "Launcher", subtitle: "Hold ⌘ and draw a shape to open an app, run a tool or flip a switch.",
        content: { AnyView(GestureSettings()) }
    )
}
