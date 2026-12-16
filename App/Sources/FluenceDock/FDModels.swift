import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - Enums

protocol FDChoice: CaseIterable, Hashable, Codable, RawRepresentable where RawValue == String {
    var title: String { get }
}

enum FDDockStyle: String, FDChoice { case floating, taskbar
    var title: String { self == .floating ? "Floating" : "Taskbar" } }
enum FDColorScheme: String, FDChoice { case system, light, dark
    var title: String { rawValue.capitalized } }
enum FDIndicator: String, FDChoice { case none, dot, card
    var title: String { rawValue.capitalized } }
enum FDMagnification: String, FDChoice { case none, normal, wavy, bounce
    var title: String { rawValue.capitalized } }
enum FDSpacing: String, FDChoice { case compact, cozy, roomy
    var title: String { rawValue.capitalized }
    var gap: CGFloat { switch self { case .compact: 2; case .cozy: 6; case .roomy: 12 } } }
enum FDCorners: String, FDChoice { case sharp, rounded, round
    var title: String { rawValue.capitalized } }
enum FDBorder: String, FDChoice { case none, thin, heavy
    var title: String { rawValue.capitalized }
    var width: CGFloat { switch self { case .none: 0; case .thin: 0.75; case .heavy: 2 } } }
enum FDBackground: String, FDChoice { case liquid, frosted, solid, clear
    var title: String { switch self { case .liquid: "Liquid Glass"; case .frosted: "Frosted"; case .solid: "Solid"; case .clear: "Clear" } } }
enum FDEdge: String, FDChoice { case bottom, left, right
    var title: String { rawValue.capitalized }
    var vertical: Bool { self != .bottom } }
enum FDClickActive: String, FDChoice { case none, cycleWindows, hide, minimizeAll
    var title: String { switch self { case .none: "Nothing"; case .cycleWindows: "Cycle Windows"; case .hide: "Hide App"; case .minimizeAll: "Minimize All" } } }
enum FDOpenPanels: String, FDChoice { case hover, longPress, optionClick
    var title: String { switch self { case .hover: "Hover"; case .longPress: "Long Press"; case .optionClick: "Option-Click" } } }
enum FDModifier: String, FDChoice { case option, command, control
    var title: String { switch self { case .option: "Option ⌥"; case .command: "Command ⌘"; case .control: "Control ⌃" } }
    var flag: CGEventFlags { switch self { case .option: .maskAlternate; case .command: .maskCommand; case .control: .maskControl } }
    /// Device-dependent bits for the left and right key.
    var leftBit: UInt64 { switch self { case .option: 0x20; case .command: 0x08; case .control: 0x01 } }
    var rightBit: UInt64 { switch self { case .option: 0x40; case .command: 0x10; case .control: 0x2000 } } }
enum FDModSide: String, FDChoice { case either, left, right
    var title: String { rawValue.capitalized } }
enum FDActivation: String, FDChoice { case onRelease, onClick
    var title: String { self == .onRelease ? "On Key Release" : "On Click or Return" } }
enum FDBackKey: String, FDChoice { case shift, grave
    var title: String { self == .shift ? "Shift" : "` (Backtick)" } }
enum FDIconGesture: String, FDChoice { case none, quit, forceQuit, hideUnhide, minimizeAll, closeAll, newWindow, showPreviews, showInFinder, relaunch, showExpose
    var title: String { switch self {
        case .none: "None"; case .quit: "Quit"; case .forceQuit: "Force Quit"; case .hideUnhide: "Hide / Unhide"; case .minimizeAll: "Minimize All"
        case .closeAll: "Close All Windows"; case .newWindow: "New Window"; case .showPreviews: "Show Window Previews"; case .showInFinder: "Show in Finder"
        case .relaunch: "Relaunch"; case .showExpose: "Show Exposé" } } }
enum FDRightClick: String, FDChoice { case native, cards
    var title: String { rawValue.capitalized } }
enum FDFolderStyle: String, FDChoice { case list, grid, accordion
    var title: String { rawValue.capitalized } }
enum FDOpenFolders: String, FDChoice { case finder, popup
    var title: String { self == .finder ? "Finder" : "Fan-out Panel" } }
enum FDPanelAnim: String, FDChoice { case fade, scale, none
    var title: String { rawValue.capitalized } }
enum FDCaptureQuality: String, FDChoice { case low, medium, high
    var title: String { rawValue.capitalized } }
enum FDVisibility: String, FDChoice { case always, onHover, never
    var title: String { switch self { case .always: "Always"; case .onHover: "On Hover"; case .never: "Never" } } }
enum FDCardCorner: String, FDChoice { case topLeading, topTrailing, bottomLeading, bottomTrailing
    var title: String { switch self { case .topLeading: "Top Leading"; case .topTrailing: "Top Trailing"; case .bottomLeading: "Bottom Leading"; case .bottomTrailing: "Bottom Trailing" } }
    var alignment: Alignment { switch self { case .topLeading: .topLeading; case .topTrailing: .topTrailing; case .bottomLeading: .bottomLeading; case .bottomTrailing: .bottomTrailing } } }
enum FDWindowAction: String, FDChoice { case close, minimize, fullscreen, hideApp, quitApp, newWindow, maximize, tileLeft, tileRight, tileTop, tileBottom, tileTopLeft, tileTopRight, tileBottomLeft, tileBottomRight, center
    var title: String { switch self {
        case .close: "Close Window"; case .minimize: "Minimize"; case .fullscreen: "Full Screen"; case .hideApp: "Hide App"; case .quitApp: "Quit App"
        case .newWindow: "New Window"; case .maximize: "Maximize"; case .tileLeft: "Left Half"; case .tileRight: "Right Half"; case .tileTop: "Top Half"; case .tileBottom: "Bottom Half"
        case .tileTopLeft: "Top Left Quarter"; case .tileTopRight: "Top Right Quarter"; case .tileBottomLeft: "Bottom Left Quarter"; case .tileBottomRight: "Bottom Right Quarter"; case .center: "Center" } }
    var symbol: String { switch self {
        case .close: "xmark"; case .minimize: "minus"; case .fullscreen: "arrow.up.left.and.arrow.down.right"; case .hideApp: "eye.slash"; case .quitApp: "power"
        case .newWindow: "plus"; case .maximize: "rectangle.fill"; case .tileLeft: "rectangle.lefthalf.filled"; case .tileRight: "rectangle.righthalf.filled"
        case .tileTop: "rectangle.tophalf.filled"; case .tileBottom: "rectangle.bottomhalf.filled"; case .tileTopLeft: "rectangle.inset.topleft.filled"; case .tileTopRight: "rectangle.inset.topright.filled"
        case .tileBottomLeft: "rectangle.inset.bottomleft.filled"; case .tileBottomRight: "rectangle.inset.bottomright.filled"; case .center: "rectangle.center.inset.filled" } }
    var color: Color { switch self { case .close: .red; case .minimize: .yellow; case .fullscreen: .green; case .hideApp: .blue; case .quitApp: .orange; default: .gray } } }
enum FDMiddleClick: String, FDChoice { case none, launchNew, quit, hide
    var title: String { switch self { case .none: "Nothing"; case .launchNew: "Open New Window"; case .quit: "Quit"; case .hide: "Hide" } } }
enum FDTooltipStyle: String, FDChoice { case floating, instant
    var title: String { rawValue.capitalized } }
enum FDRunningOrder: String, FDChoice { case processStart, alphabetical, lastUsed
    var title: String { switch self { case .processStart: "Process Start Time"; case .alphabetical: "Alphabetical"; case .lastUsed: "Last Used" } } }

// MARK: - Items and profiles

struct FDItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case app, folder, file, link, separator, spacer, group }
    var id = UUID()
    var kind: Kind
    var bundleID: String?
    var path: String?
    var url: String?
    var label: String?
    var children: [FDItem] = []

    init(id: UUID = UUID(), kind: Kind, bundleID: String? = nil, path: String? = nil, url: String? = nil, label: String? = nil, children: [FDItem] = []) {
        self.id = id; self.kind = kind; self.bundleID = bundleID; self.path = path; self.url = url; self.label = label; self.children = children
    }

    /// Tolerant on purpose: items saved before a field existed must still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        children = try c.decodeIfPresent([FDItem].self, forKey: .children) ?? []
    }

    var fileURL: URL? { path.map { URL(fileURLWithPath: $0) } }
    var displayName: String {
        if let label, !label.isEmpty { return label }
        switch kind {
        case .app, .folder, .file:
            return fileURL.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "Item"
        case .link: return URL(string: url ?? "")?.host ?? "Link"
        case .separator: return "Separator"
        case .spacer: return "Spacer"
        case .group: return (label?.isEmpty == false ? label! : "Group")
        }
    }
    static func app(at url: URL) -> FDItem {
        FDItem(kind: .app, bundleID: Bundle(url: url)?.bundleIdentifier, path: url.path)
    }
}

struct FDProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "Default"
    var symbol = "house"
    var enabled = true
    var items: [FDItem] = []
    var showRunningApps = true
    var stackOpenApps = false
    var runningOrder: FDRunningOrder = .processStart
    var showHandoff = true
    var windowlessApps = true
    var runningCurrentSpaceOnly = false
    var runningSeparator = true
    var keepGroupedVisible = true
    var groupOpenFirst = false
    var ungroupedWindows = false
    var showWindowTitles = false
    var showMinimizedFromMenuBarApps = false
    var showTrash = true
    var expandFolders = false
    var enhancedIndicators = true
    var singleWindowDot = false
    var notificationBadges = false
    var linkedApps: [String] = []
    var countCurrentSpaceOnly = false
    var includeDockedMinimized = false
    var customIconPath: String?
    var backgroundImagePath: String?
}

// MARK: - Settings

enum FDQuickKind: String, Codable, CaseIterable { case openSettings, restartApp, quitApp, fileTray, launchItem, runShortcut, empty
    var title: String { switch self { case .openSettings: "Open Settings"; case .restartApp: "Restart App"; case .quitApp: "Quit App"; case .fileTray: "File Tray"; case .launchItem: "Launch Item"; case .runShortcut: "Run Shortcut"; case .empty: "Empty" } }
    var symbol: String { switch self { case .openSettings: "gearshape"; case .restartApp: "arrow.triangle.2.circlepath"; case .quitApp: "xmark.square"; case .fileTray: "tray.and.arrow.down"; case .launchItem: "arrow.up.forward.app"; case .runShortcut: "bolt"; case .empty: "square.dashed" } } }

struct FDQuickAction: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: FDQuickKind = .empty
    var name = ""
    var symbol = ""
    var target = ""
    var scale: Double = 1
    var showInCC = true
    var label: String { name.isEmpty ? kind.title : name }
    var icon: String { symbol.isEmpty ? kind.symbol : symbol }
}

enum FDPinnedSort: String, FDChoice { case manual, aToZ
    var title: String { self == .manual ? "Manual" : "A to Z" } }

struct FDSettings: Codable, Equatable, Sendable {
    var enabled = false
    // Appearance
    var dockStyle: FDDockStyle = .floating
    var showProfileButton = true
    var colorScheme: FDColorScheme = .system
    var iconSize: Double = 48
    var dockTextSize: Double = 11
    var indicator: FDIndicator = .dot
    var dimMinimized = true
    var dimOpacity: Double = 0.6
    var magnification: FDMagnification = .normal
    var magnifyScale: Double = 1.7
    var magnifyRadius: Double = 120
    var spacing: FDSpacing = .cozy
    var corners: FDCorners = .rounded
    var border: FDBorder = .thin
    var background: FDBackground = .liquid
    var glassOpacity: Double = 1.0
    var glassScrim: Double = 0.0
    var glassRim: Double = 0.45
    var panelColorScheme: FDColorScheme = .dark
    var accentHex = ""
    var keepIconsIdeal = false
    var liveAppIcons = true
    var rightClickMenus: FDRightClick = .native
    var folderStyle: FDFolderStyle = .list
    var openFoldersWith: FDOpenFolders = .finder
    var reflectiveShelf = false
    var liquidCrest = false
    // Placement & hiding
    var dockDisplay = "main"
    var menuBarIcon = false
    var avoidOverlap = false
    var flushToDock = false
    var noResizeApps: [String] = []
    var nativeDockPosition: FDEdge = .bottom
    var edge: FDEdge = .bottom
    var screenMargin: Double = 8
    var autoHide = false
    var hideInFullscreen = true
    var hideNativeDock = true
    var restoreNativeOnQuit = true
    // Interactions
    var clickActive: FDClickActive = .cycleWindows
    var openPanelsWith: FDOpenPanels = .hover
    var previewDelay: Double = 0.12
    var longPressDelay: Double = 0.5
    // Window previews
    var previewsEnabled = true
    var windowsCurrentSpaceOnly = false
    var windowsCurrentMonitorOnly = false
    var windowsIncludeHidden = true
    var markHidden = true
    var dimHiddenWindows = true
    var ignoreSingleWindowApps = false
    var previewsPlaceholder = true
    var maxRows: Int = 3
    var compactThreshold: Int = 8
    var dynamicImageSizing = true
    var showAppHeader = true
    var panelTextSize: Double = 12
    var titleVisibility: FDVisibility = .always
    var titlePosition: FDCardCorner = .topTrailing
    var titlePill = true
    var controlsVisibility: FDVisibility = .always
    var controlsPosition: FDCardCorner = .topLeading
    var enabledActions: [FDWindowAction] = [.close, .minimize, .fullscreen, .hideApp]
    var monochromeControls = false
    var controlsPill = false
    var controlSize: Double = 18
    // Switcher, Glance, shortcuts
    var shortcutsEnabled = true
    var initializerKey: FDModifier = .option
    var modifierSide: FDModSide = .either
    var switcherEnabled = true
    var switcherDelay: Double = 0.12
    var windowActivation: FDActivation = .onRelease
    var switcherSearch = true
    var switcherPinnedFirst = true
    var switcherIncludeMinimized = true
    var switcherCurrentSpaceOnly = false
    var switcherBackKey: FDBackKey = .shift
    var navigatorKey = "w"
    var currentAppKey = "`"
    var cycleProfileKey = "p"
    var controlCenterKey = "c"
    var toggleHiddenKey = "h"
    var hideActiveKey = "d"
    var letterNavigation = false
    var glanceEnabled = false
    var glanceCycleKey = "a"
    var glanceIgnoreSingle = false
    // Gestures
    var gesturesEnabled = true
    var pinchIn: FDIconGesture = .none
    var pinchOut: FDIconGesture = .none
    var swipeToward: FDIconGesture = .quit
    // Shared style
    var previewWidth: Double = 300
    var selectionOpacity: Double = 0.4
    var showPreviewBackground = true
    var clearPanelGlass = true
    var animations = true
    var cacheDuration: Double = 30
    var captureQuality: FDCaptureQuality = .medium
    var livePreviews = false
    var imageScale: Double = 1.0
    var excludedPreviewApps: [String] = []
    var appSense = false
    var middleClick: FDMiddleClick = .quit
    var confirmRemove = true
    var minimizeIntoDock = false
    var quitAfterLastWindow = false
    var bounceOnLaunch = true
    var tooltips = true
    var tooltipStyle: FDTooltipStyle = .floating
    var haptics = true
    var animationSpeed: Double = 1.0
    var instantHover = false
    var panelHideDelay: Double = 0.3
    var panelAnimation: FDPanelAnim = .fade
    var hoverHaptics = false
    var neverBounceApps: [String] = []
    var isolatedApps: [String] = []
    var scrollSensitivity: Double = 1.0
    var menuCommands = true
    var directProfileShortcuts = false
    // Control Center
    var ccPinned = true
    var ccRunning = true
    var ccProfiles = true
    var ccSystem = true
    var ccPower = true
    var ccQuick = true
    var ccSort: FDPinnedSort = .manual
    var ccPinnedItems: [FDItem] = []
    var ccActions: [FDQuickAction] = [FDQuickAction(kind: .openSettings), FDQuickAction(kind: .quitApp), FDQuickAction(kind: .fileTray)]
    var ccPanelLeft: Double = FDMetrics.controlCenterLeftColumn
    var ccPanelRight: Double = FDMetrics.controlCenterRightColumn
    var badgeInterval: Double = 5
    // File Tray
    var trayEnabled = true
    var use24Hour = false
    var trayScrollOpen = true
    var openOnFileDrag = true
    var trayClick: FDTrayClick = .open
    var trayConfirmTrash = true
    var trayThumbnails = true
    var trayKeepFiles = true
    var trayAirDrop = true
    var trayPinnedFolders: [String] = []
    var trayHidePinned = false
    var dockDrop: FDDockDrop = .tray
    // Widgets
    var showWidgets = true
    var revealStacks = true
    var autoReturnDelay: Double = 5
    var widgetStyle: FDWidgetStyle = .card
    var widgetLook: FDWidgetLook = .glass
    var widgetLooks: [String: FDWidgetLook] = [:]
    // Trash
    var confirmEmptyTrash = true
    var trashEmptyIcon = ""
    var trashFullIcon = ""
    var trashClickMenu = false
    var trashAskFinder = true
}

@MainActor
@Observable
final class FDStore {
    static let shared = FDStore()
    static let key = "fdd.v1"

    var s: FDSettings { didSet { if s != oldValue { scheduleSave(); onSettings?() } } }
    var profiles: [FDProfile] { didSet { scheduleSave(); onProfiles?() } }
    var activeProfileID: UUID { didSet { scheduleSave(); onProfiles?() } }
    var stacks: [FDStack] { didSet { scheduleSave(); onProfiles?() } }
    var trayFiles: [String] { didSet { scheduleSave() } }
    var selectedProfileID: UUID

    @ObservationIgnored var onSettings: (() -> Void)?
    @ObservationIgnored var onProfiles: (() -> Void)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private struct Blob: Codable {
        var settings: FDSettings
        var profiles: [FDProfile]
        var active: UUID
        var stacks: [FDStack] = []
        var tray: [String] = []
    }

    var active: FDProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first ?? FDProfile()
    }

    init() {
        let loaded = Self.load()
        if let loaded {
            s = loaded.settings
            profiles = loaded.profiles
            stacks = loaded.stacks
            trayFiles = loaded.settings.trayKeepFiles ? loaded.tray.filter { FileManager.default.fileExists(atPath: $0) } : []
            let active = loaded.profiles.contains { $0.id == loaded.active } ? loaded.active : loaded.profiles[0].id
            activeProfileID = active
            selectedProfileID = active
        } else {
            var profile = FDProfile()
            profile.items = FDNativeDock.cloneItems()
            s = FDSettings()
            profiles = [profile]
            stacks = []
            trayFiles = []
            activeProfileID = profile.id
            selectedProfileID = profile.id
        }
    }

    /// Saved values laid over the defaults, so a setting added later never invalidates what was saved.
    private static func merged<T: Codable>(_ saved: Any?, default value: T) -> T {
        guard let saved = saved as? [String: Any],
              let base = (try? JSONEncoder().encode(value)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] else { return value }
        var out = base
        for (k, v) in saved where base[k] != nil { out[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: out), let decoded = try? JSONDecoder().decode(T.self, from: data) else { return value }
        return decoded
    }

    private static func load() -> Blob? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let settings = merged(root["settings"], default: FDSettings())
        let profiles = ((root["profiles"] as? [Any]) ?? []).map { merged($0, default: FDProfile()) }
        guard !profiles.isEmpty else { return nil }
        let active = (root["active"] as? String).flatMap(UUID.init(uuidString:)) ?? profiles[0].id
        let stacks = ((root["stacks"] as? [Any]) ?? []).map { merged($0, default: FDStack()) }
        return Blob(settings: settings, profiles: profiles, active: active, stacks: stacks, tray: (root["tray"] as? [String]) ?? [])
    }

    func profile(_ id: UUID) -> FDProfile? { profiles.first { $0.id == id } }

    func update(_ id: UUID, _ change: (inout FDProfile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        var p = profiles[i]
        change(&p)
        if p != profiles[i] { profiles[i] = p }
    }

    func binding<T>(_ id: UUID, _ key: WritableKeyPath<FDProfile, T>) -> (get: () -> T, set: (T) -> Void) {
        ({ self.profile(id)?[keyPath: key] ?? FDProfile()[keyPath: key] }, { v in self.update(id) { $0[keyPath: key] = v } })
    }

    func addProfile() {
        var p = FDProfile()
        p.name = "Profile \(profiles.count + 1)"
        p.symbol = ["briefcase", "paintbrush", "desktopcomputer", "gamecontroller", "book"][profiles.count % 5]
        profiles.append(p)
        selectedProfileID = p.id
    }

    func duplicate(_ id: UUID) {
        guard var p = profile(id) else { return }
        p.id = UUID()
        p.name += " Copy"
        p.items = p.items.map { var i = $0; i.id = UUID(); return i }
        profiles.append(p)
        selectedProfileID = p.id
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles[0].id }
        if selectedProfileID == id { selectedProfileID = profiles[0].id }
    }

    func cycleProfile() {
        let enabled = profiles.filter(\.enabled)
        guard enabled.count > 1, let i = enabled.firstIndex(where: { $0.id == activeProfileID }) else { return }
        activeProfileID = enabled[(i + 1) % enabled.count].id
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// The whole dock setup as JSON, for backup or moving to another Mac.
    func exportData() -> Data? {
        let blob = Blob(settings: s, profiles: profiles, active: activeProfileID, stacks: stacks, tray: [])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(blob)
    }

    func importData(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let settings = Self.merged(root["settings"], default: FDSettings())
        let profs = ((root["profiles"] as? [Any]) ?? []).map { Self.merged($0, default: FDProfile()) }
        guard !profs.isEmpty else { return false }
        var imported = settings
        imported.enabled = s.enabled
        s = imported
        profiles = profs
        stacks = ((root["stacks"] as? [Any]) ?? []).map { Self.merged($0, default: FDStack()) }
        activeProfileID = profs[0].id
        selectedProfileID = profs[0].id
        return true
    }

    func saveNow() {
        let blob = Blob(settings: s, profiles: profiles, active: activeProfileID, stacks: stacks, tray: trayFiles)
        if let data = try? JSONEncoder().encode(blob) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - Native Dock

/// Reads the macOS Dock's own preferences, and hides or restores it.
enum FDNativeDock {
    private static var domain: CFString { "com.apple.dock" as CFString }
    static let savedKey = "fdd.nativeDockOriginal"
    private static let absent = "__absent__"
    private static let keys = ["autohide", "autohide-delay", "autohide-time-modifier"]

    /// The apps, folders and files in the user's Dock, in order.
    static func cloneItems() -> [FDItem] {
        var items: [FDItem] = []
        func url(from tile: [String: Any]) -> URL? {
            guard let data = tile["file-data"] as? [String: Any], let s = data["_CFURLString"] as? String else { return nil }
            return URL(string: s) ?? URL(fileURLWithPath: s)
        }
        if let apps = CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [[String: Any]] {
            for entry in apps {
                guard let tile = entry["tile-data"] as? [String: Any] else { continue }
                if (entry["tile-type"] as? String) == "spacer-tile" { items.append(FDItem(kind: .spacer)); continue }
                guard let u = url(from: tile), u.isFileURL else { continue }
                items.append(.app(at: u))
            }
        }
        if let others = CFPreferencesCopyAppValue("persistent-others" as CFString, domain) as? [[String: Any]] {
            if !items.isEmpty { items.append(FDItem(kind: .separator)) }
            for entry in others {
                guard let tile = entry["tile-data"] as? [String: Any], let u = url(from: tile), u.isFileURL else { continue }
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir)
                items.append(FDItem(kind: isDir.boolValue ? .folder : .file, path: u.path))
            }
        }
        if items.isEmpty {
            let defaults = ["com.apple.finder", "com.apple.Safari", "com.apple.Notes", "com.apple.systempreferences"]
            for id in defaults {
                if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { items.append(.app(at: u)) }
            }
        }
        return items
    }

    static func setOrientation(_ edge: FDEdge) {
        let current = (CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String) ?? "bottom"
        guard current != edge.rawValue else { return }
        CFPreferencesSetAppValue("orientation" as CFString, edge.rawValue as CFString, domain)
        CFPreferencesAppSynchronize(domain)
        restartDock()
    }

    static var isHidden: Bool { UserDefaults.standard.dictionary(forKey: savedKey) != nil }

    @discardableResult
    static func hide() -> Bool {
        guard !isHidden else { return true }
        var original: [String: Any] = [:]
        for key in keys { original[key] = CFPreferencesCopyAppValue(key as CFString, domain) ?? (absent as CFString) }
        CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanTrue, domain)
        CFPreferencesSetAppValue("autohide-delay" as CFString, 1000 as CFNumber, domain)
        guard CFPreferencesAppSynchronize(domain) else { return false }
        UserDefaults.standard.set(original, forKey: savedKey)
        restartDock()
        return true
    }

    @discardableResult
    static func restore() -> Bool {
        guard let original = UserDefaults.standard.dictionary(forKey: savedKey) else { return true }
        for key in keys {
            let value = original[key]
            let none = value == nil || (value as? String) == absent
            CFPreferencesSetAppValue(key as CFString, none ? nil : value as CFPropertyList?, domain)
        }
        guard CFPreferencesAppSynchronize(domain) else { return false }
        UserDefaults.standard.removeObject(forKey: savedKey)
        restartDock()
        return true
    }

    private static func restartDock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
    }
}

extension FDSettings {
    var accent: Color {
        guard accentHex.count == 6, let v = UInt32(accentHex, radix: 16) else { return .accentColor }
        return Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    var panelScheme: ColorScheme? { panelColorScheme == .system ? nil : (panelColorScheme == .dark ? .dark : .light) }
}
