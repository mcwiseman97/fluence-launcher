import AppKit
import FluenceTools
import Observation
import SwiftUI

/// One thing a slice of the radial menu can do.
struct RadialAction: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    var group: String
}

/// What can go on the rings, how the choice is stored, and how a slice runs.
@MainActor
@Observable
final class RadialModel {
    static let shared = RadialModel()

    static let enabledKey = "radialEnabled"
    static let triggerKey = "radialFourFingerClick"
    static let mouseButtonKey = "radialMouseButton"
    static let fingerCountKey = "radialFingerCount"
    static let innerKey = "radialInner"
    static let outerKey = "radialOuter"
    static let allowed = 4...12

    static let defaultInner = ["layout:Maximize", "layout:Right Half", "layout:Top Right", "layout:Bottom Right",
                               "layout:Bottom Left", "layout:Top Left", "layout:Left Half"]
    static let defaultOuter = ["tool:ask-ai", "tool:clipboard", "tool:notes", "tool:text-grab", "tool:color-picker",
                               "tool:snippets", "launcher", "caffeine"]

    private(set) var inner: [String]
    private(set) var outer: [String]

    private init() {
        let defaults = UserDefaults.standard
        inner = defaults.stringArray(forKey: Self.innerKey) ?? Self.defaultInner
        outer = defaults.stringArray(forKey: Self.outerKey) ?? Self.defaultOuter
        let stored = defaults.integer(forKey: Self.mouseButtonKey)
        mouseButton = stored >= 2 ? stored : nil
    }

    /// True while Settings is waiting for the next mouse button press to assign.
    var learningMouseButton = false

    /// The extra mouse button (button number 2 and up) that toggles the menu, if one is set.
    var mouseButton: Int? {
        didSet { UserDefaults.standard.set(mouseButton ?? -1, forKey: Self.mouseButtonKey) }
    }

    func learnMouseButton() { learningMouseButton = true }
    func cancelLearning() { learningMouseButton = false }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    /// How many fingers make the opening click: 3 or 4 (4 is the default).
    var fingerCount: Int {
        UserDefaults.standard.integer(forKey: Self.fingerCountKey) == 3 ? 3 : 4
    }

    /// Whether `fingers` on the trackpad at the moment of a click counts as the chosen gesture. A resting thumb
    /// on top of a four-finger click is tolerated; a three-finger click means exactly three.
    func matchesGesture(fingers: Int) -> Bool {
        fingerCount == 3 ? fingers == 3 : (4...5).contains(fingers)
    }

    var fourFingerClick: Bool { UserDefaults.standard.object(forKey: Self.triggerKey) as? Bool ?? true }

    // MARK: Catalog

    /// Everything that can be placed on a ring, grouped for the Add menu.
    var catalog: [RadialAction] {
        var items: [RadialAction] = WindowLayout.allCases.map {
            RadialAction(id: "layout:" + $0.rawValue, title: $0.rawValue, symbol: $0.symbol, group: "Window layouts")
        }
        items.append(RadialAction(id: "restore", title: "Restore Window Size", symbol: "arrow.uturn.backward", group: "Window layouts"))
        items.append(RadialAction(id: "next-display", title: "Move to Next Display", symbol: "rectangle.2.swap", group: "Window layouts"))
        items += ToolRegistry.tools.map {
            RadialAction(id: "tool:" + $0.id, title: $0.title, symbol: $0.symbol, group: "Tools")
        }
        items += [
            RadialAction(id: "launcher", title: "Open Launcher", symbol: "command", group: "App"),
            RadialAction(id: "caffeine", title: "Toggle Caffeine", symbol: "cup.and.saucer", group: "App"),
            RadialAction(id: "settings", title: "Settings", symbol: "gearshape", group: "App"),
        ]
        items += DockBarController.shared.allWidgets().filter { !$0.id.hasPrefix("folder:") }.map {
            RadialAction(id: "widget:" + $0.id, title: $0.title + " (Dock)", symbol: $0.symbol, group: "Dock widgets")
        }
        items += ScenesModel.shared.scenes.map {
            RadialAction(id: "scene:" + $0.id.uuidString, title: "Scene: " + $0.name, symbol: $0.symbol, group: "Scenes")
        }
        return items
    }

    func action(_ id: String) -> RadialAction? {
        if id.hasPrefix("app:") {
            let path = String(id.dropFirst(4))
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            return RadialAction(id: id, title: name, symbol: "app", group: "Apps")
        }
        return catalog.first { $0.id == id }
    }

    func resolved(_ ids: [String]) -> [RadialAction] { ids.compactMap(action) }

    // MARK: Editing

    enum Ring: String, CaseIterable, Identifiable {
        case inner = "Inner Ring", outer = "Outer Ring"
        var id: String { rawValue }
    }

    func ids(_ ring: Ring) -> [String] { ring == .inner ? inner : outer }

    private func set(_ ids: [String], for ring: Ring) {
        let trimmed = Array(ids.prefix(Self.allowed.upperBound))
        switch ring {
        case .inner: inner = trimmed; UserDefaults.standard.set(trimmed, forKey: Self.innerKey)
        case .outer: outer = trimmed; UserDefaults.standard.set(trimmed, forKey: Self.outerKey)
        }
    }

    func add(_ id: String, to ring: Ring) {
        let current = ids(ring)
        guard current.count < Self.allowed.upperBound, !current.contains(id) else { return }
        set(current + [id], for: ring)
    }

    func remove(_ id: String, from ring: Ring) {
        let current = ids(ring)
        guard current.count > Self.allowed.lowerBound else { return }
        set(current.filter { $0 != id }, for: ring)
    }

    func move(_ id: String, in ring: Ring, by offset: Int) {
        var current = ids(ring)
        guard let index = current.firstIndex(of: id), current.indices.contains(index + offset) else { return }
        current.swapAt(index, index + offset)
        set(current, for: ring)
    }

    func reset(_ ring: Ring) { set(ring == .inner ? Self.defaultInner : Self.defaultOuter, for: ring) }

    // MARK: Running a slice

    func perform(_ id: String) {
        let delegate = AppDelegate.shared
        switch true {
        case id.hasPrefix("layout:"):
            if let layout = WindowLayout(rawValue: String(id.dropFirst(7))) {
                if WindowManager.apply(layout) != nil { NSSound.beep() }
            }
        case id == "restore": if WindowManager.restore() != nil { NSSound.beep() }
        case id == "next-display": if WindowManager.moveToNextDisplay() != nil { NSSound.beep() }
        case id.hasPrefix("tool:"): delegate?.openTool(String(id.dropFirst(5)))
        case id == "launcher": delegate?.showLauncher()
        case id == "settings": delegate?.openSettings()
        case id == "caffeine":
            let caffeine = CaffeineService.shared
            if caffeine.isActive { caffeine.stop() } else { caffeine.start(for: nil) }
        case id.hasPrefix("widget:"):
            let widget = String(id.dropFirst(7))
            if DockBarController.shared.isEnabled { DockBarController.shared.setPopup(true, for: widget) } else { NSSound.beep() }
        case id.hasPrefix("scene:"):
            if let uuid = UUID(uuidString: String(id.dropFirst(6))), let scene = ScenesModel.shared.scene(uuid) {
                ScenesModel.shared.launch(scene)
            }
        case id.hasPrefix("app:"):
            let url = URL(fileURLWithPath: String(id.dropFirst(4)))
            if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        default: NSSound.beep()
        }
    }
}
