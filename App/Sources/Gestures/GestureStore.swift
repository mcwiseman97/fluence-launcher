import AppKit
import Foundation
import Observation

/// What a gesture does when it is drawn.
enum GestureAction: Codable, Equatable {
    case app(bundleID: String, path: String, name: String)
    case tool(id: String)
    case toggleCaffeine
    case toggleDock
    case system(String)
    case scene(UUID)

    /// The system commands a gesture may run. Ones that lose work or can't be undone (restart, shut down, log
    /// out, empty the Trash) are left out: a shape drawn by accident must never be able to do those.
    static let systemCommands: [SystemCommand] = [.toggleDarkMode, .lock, .sleepDisplay, .sleep]

    @MainActor var title: String {
        switch self {
        case .app(_, _, let name): "Open \(name)"
        case .tool(let id): ToolRegistry.tool(id: id)?.title ?? "A tool that is no longer there"
        case .toggleCaffeine: "Turn Caffeine On or Off"
        case .toggleDock: "Switch Between the Fluence Dock and the macOS Dock"
        case .system(let raw): SystemCommand(rawValue: raw)?.title ?? "A command that is no longer there"
        case .scene(let id): ScenesModel.shared.scene(id).map { "Start “\($0.name)”" } ?? "A scene that is no longer there"
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .app: "app.dashed"
        case .tool(let id): ToolRegistry.tool(id: id)?.symbol ?? "questionmark.square.dashed"
        case .toggleCaffeine: "cup.and.saucer.fill"
        case .toggleDock: "dock.arrow.up.rectangle"
        case .system(let raw): SystemCommand(rawValue: raw)?.symbol ?? "questionmark.square.dashed"
        case .scene(let id): ScenesModel.shared.scene(id)?.symbol ?? "square.stack.3d.up"
        }
    }

    @MainActor func perform() {
        switch self {
        case .app(let bundleID, let path, _):
            // A running app is brought forward directly, which is quicker than asking for it to be opened.
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, !running.isTerminated {
                running.unhide()
                if running.activate(options: [.activateAllWindows]) { return }
            }
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                ?? (FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil)
            guard let url else { NSSound.beep(); return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .tool(let id):
            guard let tool = ToolRegistry.tool(id: id), ToolSettings.shared.isEnabled(tool) else { NSSound.beep(); return }
            AppDelegate.shared?.openTool(id, immediately: true)
        case .toggleCaffeine:
            let caffeine = CaffeineService.shared
            if caffeine.isActive { caffeine.stop() } else { caffeine.start(for: nil) }
        case .toggleDock:
            let dock = FluenceDockController.shared
            UserDefaults.standard.set(!dock.isEnabled, forKey: FluenceDockController.enabledKey)
            dock.apply()
        case .system(let raw):
            guard let command = SystemCommand(rawValue: raw), Self.systemCommands.contains(command) else { NSSound.beep(); return }
            command.run()
        case .scene(let id):
            guard let scene = ScenesModel.shared.scene(id) else { NSSound.beep(); return }
            ScenesModel.shared.launch(scene)
        }
    }
}

/// One trained gesture: the shape as it was drawn each time, and what it does.
struct DrawnGesture: Codable, Identifiable, Equatable {
    var id = UUID()
    var action: GestureAction
    /// Each training drawing, already in comparable form.
    var samples: [[CGPoint]]
}

/// The gestures you have taught, and the file they are kept in.
@MainActor
@Observable
final class GestureStore {
    static let shared = GestureStore()
    static let enabledKey = "drawGesturesEnabled"
    static let samplesNeeded = 3
    static let limit = 40

    private(set) var gestures: [DrawnGesture] = []
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let fileURL: URL

    /// `--gesture-store <file>` points a test copy at its own file.
    init() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--gesture-store"), args.indices.contains(index + 1) {
            fileURL = URL(fileURLWithPath: args[index + 1])
        } else {
            fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Fluence Launcher/Gestures/gestures.json")
        }
        if let data = try? Data(contentsOf: fileURL), data.count < 2_000_000,
           let saved = try? JSONDecoder().decode([DrawnGesture].self, from: data) {
            // Anything that isn't a whole, well-formed gesture is left out rather than trusted.
            gestures = saved.filter { gesture in
                !gesture.samples.isEmpty && gesture.samples.allSatisfy { sample in
                    sample.count == GestureRecognizer.pointCount && sample.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 2 && abs($0.y) <= 2 }
                }
            }.prefix(Self.limit).map { $0 }
        }
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(gestures).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Gestures: couldn't save: %@", error.localizedDescription)
        }
        onChange?()
    }

    func add(_ gesture: DrawnGesture) {
        guard gestures.count < Self.limit else { return }
        gestures.append(gesture)
        save()
    }

    func remove(_ id: UUID) {
        gestures.removeAll { $0.id == id }
        save()
    }

    func setAction(_ action: GestureAction, for id: UUID) {
        guard let index = gestures.firstIndex(where: { $0.id == id }), gestures[index].action != action else { return }
        gestures[index].action = action
        save()
    }

    /// The existing gesture a new shape would be confused with, if any.
    func clash(with sample: [CGPoint], ignoring: UUID? = nil) -> DrawnGesture? {
        gestures.filter { $0.id != ignoring }
            .map { (gesture: $0, score: GestureRecognizer.score(sample, against: $0.samples)) }
            .filter { $0.score >= GestureRecognizer.clashScore }
            .max { $0.score < $1.score }?.gesture
    }

    /// The closest gesture and its score, whether or not it is close enough to run. For the try-it pad.
    func closest(to drawing: [CGPoint]) -> (gesture: DrawnGesture, score: Double)? {
        guard let best = GestureRecognizer.ranked(drawing, in: gestures.map { (id: $0.id, samples: $0.samples) }).first,
              let gesture = gestures.first(where: { $0.id == best.id }) else { return nil }
        return (gesture, best.score)
    }

    func match(_ drawing: [CGPoint]) -> DrawnGesture? {
        guard let found = GestureRecognizer.match(drawing, in: gestures.map { (id: $0.id, samples: $0.samples) }) else { return nil }
        return gestures.first { $0.id == found.id }
    }
}
