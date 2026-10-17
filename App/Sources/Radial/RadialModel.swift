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

    /// A slice that opens a ring of its own instead of doing something.
    var isGroup: Bool { id.hasPrefix("group:") }
}

/// A saved arrangement of the two rings, optionally for particular apps. The default set is the pair of rings kept in
/// `RadialModel.inner` / `outer`; every other set belongs to the apps it lists.
struct RadialSet: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Bundle identifiers of the apps this set is used in.
    var apps: [String] = []
    var inner: [String]
    var outer: [String]
}

/// What a slice shows beyond its icon: whether a switch is on, and a count.
struct RadialLive: Equatable {
    var isOn: Bool?
    var badge: String?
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
    static let setsKey = "radialSets"
    static let flickKey = "radialFlick"
    nonisolated static let allowed = 4...12
    static let maxSets = 20

    static let defaultInner = ["layout:Maximize", "layout:Right Half", "layout:Top Right", "layout:Bottom Right",
                               "layout:Bottom Left", "layout:Top Left", "layout:Left Half"]
    static let defaultOuter = ["tool:ask-ai", "tool:clipboard", "tool:notes", "tool:text-grab", "tool:color-picker",
                               "tool:snippets", "launcher", "caffeine"]

    /// The default rings, used wherever no set is assigned to the app in front.
    private(set) var inner: [String]
    private(set) var outer: [String]
    /// Sets for particular apps.
    private(set) var sets: [RadialSet]
    /// The set Settings is editing; nil is the default rings.
    var editingSetID: UUID?

    /// Holding the opening click and flicking toward a slice picks it on release.
    var flickToChoose: Bool {
        get { UserDefaults.standard.bool(forKey: Self.flickKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.flickKey) }
    }

    private init() {
        let defaults = UserDefaults.standard
        inner = defaults.stringArray(forKey: Self.innerKey) ?? Self.defaultInner
        outer = defaults.stringArray(forKey: Self.outerKey) ?? Self.defaultOuter
        sets = defaults.data(forKey: Self.setsKey).flatMap { try? JSONDecoder().decode([RadialSet].self, from: $0) } ?? []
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
        items += WindowLayoutStore.shared.layouts.map {
            RadialAction(id: "savedlayout:" + $0.id.uuidString, title: "Layout: " + $0.name, symbol: "rectangle.3.group", group: "Saved window layouts")
        }
        items.append(RadialAction(id: "savedlayout-undo", title: "Undo Last Layout", symbol: "arrow.uturn.backward.circle", group: "Saved window layouts"))
        items += NotchQuickToggle.allCases.map {
            RadialAction(id: "toggle:" + $0.rawValue, title: $0.title, symbol: $0.symbol, group: "Switches")
        }
        items += Self.groupDefinitions.map { RadialAction(id: $0.id, title: $0.title, symbol: $0.symbol, group: "Sub-rings") }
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
        if let context = Self.contextActions[id] { return context }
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

    private var editingIndex: Int? { editingSetID.flatMap { id in sets.firstIndex { $0.id == id } } }

    func ids(_ ring: Ring) -> [String] {
        if let index = editingIndex { return ring == .inner ? sets[index].inner : sets[index].outer }
        return ring == .inner ? inner : outer
    }

    /// The set being edited, or nil for the default rings.
    var editingSet: RadialSet? { editingIndex.map { sets[$0] } }

    private func set(_ ids: [String], for ring: Ring) {
        let trimmed = Array(ids.prefix(Self.allowed.upperBound))
        if let index = editingIndex {
            if ring == .inner { sets[index].inner = trimmed } else { sets[index].outer = trimmed }
            saveSets()
            return
        }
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

    /// Drag and drop: puts `id` where `target` is.
    func move(_ id: String, onto target: String, in ring: Ring) {
        var current = ids(ring)
        guard id != target, let from = current.firstIndex(of: id), let to = current.firstIndex(of: target) else { return }
        current.insert(current.remove(at: from), at: to)
        set(current, for: ring)
    }

    func reset(_ ring: Ring) {
        if let index = editingIndex {
            // A set starts as a copy of the defaults.
            set(ring == .inner ? Self.defaultInner : Self.defaultOuter, for: ring)
            _ = index
        } else {
            set(ring == .inner ? Self.defaultInner : Self.defaultOuter, for: ring)
        }
    }

    // MARK: Sets

    private func saveSets() {
        if let data = try? JSONEncoder().encode(sets) { UserDefaults.standard.set(data, forKey: Self.setsKey) }
    }

    @discardableResult
    func addSet(named name: String, copying source: RadialSet? = nil) -> UUID? {
        guard sets.count < Self.maxSets else { return nil }
        let base = source ?? RadialSet(name: name, inner: editingSet?.inner ?? inner, outer: editingSet?.outer ?? outer)
        let copy = RadialSet(name: String(name.trimmingCharacters(in: .whitespaces).prefix(40)).isEmpty ? "Set" : String(name.prefix(40)),
                             apps: [], inner: base.inner, outer: base.outer)
        sets.append(copy)
        saveSets()
        return copy.id
    }

    func deleteSet(_ id: UUID) {
        sets.removeAll { $0.id == id }
        if editingSetID == id { editingSetID = nil }
        saveSets()
    }

    func renameSet(_ id: UUID, to name: String) {
        guard let index = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[index].name = String(name.prefix(40))
        saveSets()
    }

    func assign(app bundleID: String, to id: UUID) {
        guard Self.isValidBundleID(bundleID), let index = sets.firstIndex(where: { $0.id == id }), sets[index].apps.count < 20 else { return }
        // An app belongs to one set.
        for other in sets.indices { sets[other].apps.removeAll { $0 == bundleID } }
        sets[index].apps.append(bundleID)
        saveSets()
    }

    func unassign(app bundleID: String, from id: UUID) {
        guard let index = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[index].apps.removeAll { $0 == bundleID }
        saveSets()
    }

    static func isValidBundleID(_ text: String) -> Bool {
        text.count <= 120 && text.range(of: #"^[A-Za-z0-9][A-Za-z0-9.\-_]*$"#, options: .regularExpression) != nil
    }

    /// The rings for the app in front: its own set when one lists it, otherwise the default.
    func rings(for bundleID: String?) -> (name: String, inner: [String], outer: [String]) {
        if let bundleID, let match = sets.first(where: { $0.apps.contains(bundleID) }) {
            return (match.name, match.inner, match.outer)
        }
        return ("Default", inner, outer)
    }

    // MARK: Export and import

    private struct Exported: Codable {
        var version = 1
        var name: String
        var apps: [String]
        var inner: [String]
        var outer: [String]
    }

    func exportData(of set: RadialSet?) -> Data? {
        let source = set ?? RadialSet(name: "Default", inner: inner, outer: outer)
        let payload = Exported(name: source.name, apps: source.apps, inner: source.inner, outer: source.outer)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(payload)
    }

    enum ImportProblem: LocalizedError {
        case notASet, tooLarge, wrongSize(String), tooMany
        var errorDescription: String? {
            switch self {
            case .notASet: "That file isn't a radial menu set."
            case .tooLarge: "That file is too large to be a radial menu set."
            case .wrongSize(let ring): "The \(ring) ring needs \(RadialModel.allowed.lowerBound) to \(RadialModel.allowed.upperBound) known slices."
            case .tooMany: "You already have the most sets allowed."
            }
        }
    }

    /// Reads a set from exported JSON. Unknown slices are dropped (nothing from the file is ever run), names and app
    /// lists are cleaned, and the rings must still hold a workable number of slices.
    @discardableResult
    func importSet(_ data: Data) throws -> UUID {
        guard data.count <= 64_000 else { throw ImportProblem.tooLarge }
        guard let payload = try? JSONDecoder().decode(Exported.self, from: data), payload.version == 1 else { throw ImportProblem.notASet }
        guard sets.count < Self.maxSets else { throw ImportProblem.tooMany }
        let known = Set(catalog.map(\.id))
        func clean(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.filter { id in
                guard seen.insert(id).inserted else { return false }
                return known.contains(id) || (id.hasPrefix("app:") && id.count < 500 && !id.contains("\n"))
            }
        }
        let innerIDs = Array(clean(payload.inner).prefix(Self.allowed.upperBound))
        let outerIDs = Array(clean(payload.outer).prefix(Self.allowed.upperBound))
        guard Self.allowed.contains(innerIDs.count) else { throw ImportProblem.wrongSize("inner") }
        guard Self.allowed.contains(outerIDs.count) else { throw ImportProblem.wrongSize("outer") }
        let apps = Array(payload.apps.filter(Self.isValidBundleID).prefix(20))
        let name = String(payload.name.filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(40))
        var set = RadialSet(name: name.isEmpty ? "Imported" : name, apps: [], inner: innerIDs, outer: outerIDs)
        // Apps already given to another set stay with it.
        let taken = Set(sets.flatMap(\.apps))
        set.apps = apps.filter { !taken.contains($0) }
        sets.append(set)
        saveSets()
        return set.id
    }

    // MARK: Sub-rings and context

    struct GroupDefinition { let id: String; let title: String; let symbol: String }
    static let groupDefinitions: [GroupDefinition] = [
        GroupDefinition(id: "group:layouts", title: "Window Layouts", symbol: "rectangle.split.3x3"),
        GroupDefinition(id: "group:saved-layouts", title: "Saved Layouts", symbol: "rectangle.3.group"),
        GroupDefinition(id: "group:switches", title: "Switches", symbol: "switch.2"),
        GroupDefinition(id: "group:scenes", title: "Scenes", symbol: "square.stack.3d.up"),
        GroupDefinition(id: "group:apps", title: "Running Apps", symbol: "square.grid.2x2"),
        GroupDefinition(id: "group:widgets", title: "Dock Widgets", symbol: "rectangle.3.group.bubble"),
        GroupDefinition(id: "group:context", title: "Here", symbol: "scope"),
    ]

    /// Slices that only make sense in a particular moment (they appear in the "Here" ring, not in the Add menu).
    static let contextActions: [String: RadialAction] = {
        let list = [
            RadialAction(id: "selection:ask", title: "Ask AI About Selection", symbol: "sparkles", group: "Here"),
            RadialAction(id: "selection:search", title: "Search the Web for Selection", symbol: "magnifyingglass", group: "Here"),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }()

    /// What a selection or the app in front adds to the "Here" ring.
    func contextChildren(hasSelection: Bool, canReplaceSelection: Bool, bundleID: String?) -> [RadialAction] {
        var ids: [String] = []
        if hasSelection {
            if canReplaceSelection { ids.append("tool:text-fix") }
            ids += ["selection:ask", "selection:search", "tool:text-actions"]
        }
        if bundleID == "com.apple.finder" { ids += ["tool:shelve-selection", "tool:shelf"] }
        ids += ["layout:Maximize", "layout:Left Half", "layout:Right Half", "restore", "next-display"]
        return Array(resolved(ids).prefix(Self.allowed.upperBound))
    }

    /// The slices of a sub-ring. "Here" is filled in from the moment the menu opened.
    func children(of group: String, context: [RadialAction]) -> [RadialAction] {
        let list: [RadialAction]
        switch group {
        case "group:layouts":
            list = WindowLayout.allCases.map { RadialAction(id: "layout:" + $0.rawValue, title: $0.rawValue, symbol: $0.symbol, group: "Window layouts") }
                + resolved(["restore", "next-display"])
        case "group:saved-layouts":
            list = WindowLayoutStore.shared.layouts.map {
                RadialAction(id: "savedlayout:" + $0.id.uuidString, title: $0.name, symbol: "rectangle.3.group", group: "Saved window layouts")
            } + resolved(["savedlayout-undo"])
        case "group:switches":
            list = NotchQuickToggle.allCases.map { RadialAction(id: "toggle:" + $0.rawValue, title: $0.title, symbol: $0.symbol, group: "Switches") }
        case "group:scenes":
            list = ScenesModel.shared.scenes.map { RadialAction(id: "scene:" + $0.id.uuidString, title: $0.name, symbol: $0.symbol, group: "Scenes") }
        case "group:apps":
            let own = ProcessInfo.processInfo.processIdentifier
            list = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != own && $0.bundleURL != nil }
                .prefix(Self.allowed.upperBound + 3)
                .map { RadialAction(id: "app:" + ($0.bundleURL?.path ?? ""), title: $0.localizedName ?? "App", symbol: "app", group: "Apps") }
        case "group:widgets":
            list = DockBarController.shared.allWidgets().filter { !$0.id.hasPrefix("folder:") }.map {
                RadialAction(id: "widget:" + $0.id, title: $0.title, symbol: $0.symbol, group: "Dock widgets")
            }
        case "group:context":
            list = context
        default:
            list = []
        }
        return Array(list.prefix(Self.allowed.upperBound))
    }

    // MARK: Live state

    /// Whether a switch is on and any count to show, for the slices that have one.
    func live(_ id: String) -> RadialLive? {
        switch id {
        case "caffeine", "toggle:keepAwake": return RadialLive(isOn: CaffeineService.shared.isActive)
        case "toggle:darkMode": return RadialLive(isOn: NotchSystemToggles.isDarkMode)
        case "toggle:focus": return RadialLive(isOn: FocusBridge.shared.reasons.contains(.manual))
        case "toggle:mute": return RadialLive(isOn: HAL.isOutputMuted() ?? false)
        case "toggle:lofi": return RadialLive(isOn: LofiPlayer.shared.isPlaying)
        case "toggle:desktopIcons": return RadialLive(isOn: NotchSystemToggles.desktopIconsHidden)
        case "toggle:bluetooth": return RadialLive(isOn: BluetoothPower.shared.isOn ?? false)
        case "tool:timers":
            let count = TimerService.shared.timers.count
            return count > 0 ? RadialLive(isOn: nil, badge: "\(count)") : nil
        case "tool:shelf":
            let count = ShelfModel.shared.items.count
            return count > 0 ? RadialLive(isOn: nil, badge: "\(count)") : nil
        case "savedlayout-undo":
            let count = WindowLayoutStore.shared.undoCount
            return count > 0 ? RadialLive(isOn: nil, badge: "\(count)") : nil
        default: return nil
        }
    }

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
        case id.hasPrefix("savedlayout:"):
            if let uuid = UUID(uuidString: String(id.dropFirst(12))) { WindowLayoutStore.shared.apply(uuid) }
        case id == "savedlayout-undo": WindowLayoutStore.shared.undo()
        case id.hasPrefix("toggle:"):
            if let toggle = NotchQuickToggle(rawValue: String(id.dropFirst(7))) { flip(toggle) }
        case id.hasPrefix("tool:"): delegate?.openTool(String(id.dropFirst(5)))
        case id == "launcher": delegate?.showLauncher()
        case id == "settings": delegate?.openSettings()
        case id == "caffeine":
            let caffeine = CaffeineService.shared
            if caffeine.isActive { caffeine.stop() } else { caffeine.start(for: nil) }
        case id.hasPrefix("widget:"):
            let widget = String(id.dropFirst(7))
            if DockBarController.shared.isEnabled || FluenceDockController.shared.isEnabled { DockBarController.shared.setPopup(true, for: widget) } else { NSSound.beep() }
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

    /// The same switches the notch dashboard has.
    private func flip(_ toggle: NotchQuickToggle) {
        switch toggle {
        case .keepAwake:
            let caffeine = CaffeineService.shared
            if caffeine.isActive { caffeine.stop() } else { caffeine.start(for: nil) }
        case .darkMode: NotchSystemToggles.setDarkMode(!NotchSystemToggles.isDarkMode)
        case .focus: FocusBridge.shared.toggleManual()
        case .mute: _ = HAL.setOutputMuted(!(HAL.isOutputMuted() ?? false))
        case .lofi: LofiPlayer.shared.togglePlay()
        case .desktopIcons: NotchSystemToggles.setDesktopIconsHidden(!NotchSystemToggles.desktopIconsHidden)
        case .bluetooth: BluetoothPower.shared.set(!(BluetoothPower.shared.isOn ?? false))
        }
    }

    /// `--radial-selftest`: exercises sets, per-app rings, export and the import checks, then removes what it made.
    func selfTest() {
        let before = sets
        func report(_ name: String, _ pass: Bool) { NSLog("radial-selftest: %@ %@", name, pass ? "PASS" : "FAIL") }
        guard let id = addSet(named: "Selftest") else { return report("add set", false) }
        report("add set", sets.contains { $0.id == id })
        assign(app: "com.example.selftest", to: id)
        report("per-app rings", rings(for: "com.example.selftest").name == "Selftest" && rings(for: "com.other").name == "Default")
        let bad = Self.isValidBundleID("com.bad app\n") || Self.isValidBundleID("")
        report("rejects bad bundle id", !bad)
        editingSetID = id
        let exported = exportData(of: editingSet)
        report("export", exported != nil)
        if let exported {
            report("import round trip", (try? importSet(exported)) != nil)
        }
        let hostile = #"{"version":1,"name":"x\nEvil","apps":["../../etc","com.ok.app"],"inner":["layout:Maximize","layout:Left Half","layout:Right Half","layout:Top Left","script:rm -rf /","shell:ls"],"outer":["tool:clipboard","tool:notes","tool:snippets","tool:ask-ai"]}"#
        if let imported = try? importSet(Data(hostile.utf8)), let set = sets.first(where: { $0.id == imported }) {
            report("import drops unknown slices", !set.inner.contains { $0.hasPrefix("script:") || $0.hasPrefix("shell:") } && set.inner.count == 4)
            report("import cleans name and apps", !set.name.contains("\n") && set.apps == ["com.ok.app"])
        } else { report("import hostile set", false) }
        report("rejects tiny ring", (try? importSet(Data(#"{"version":1,"name":"t","apps":[],"inner":["layout:Maximize"],"outer":["tool:notes"]}"#.utf8))) == nil)
        report("rejects non-set", (try? importSet(Data("[1,2,3]".utf8))) == nil)
        report("rejects huge file", (try? importSet(Data(count: 100_000))) == nil)
        editingSetID = nil
        sets = before
        saveSets()
    }
}
