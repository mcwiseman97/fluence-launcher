import AppKit
import Foundation
import Observation

/// One tile in a Fluence Dock: an app, a widget, or a piece of layout.
struct DockItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case app, widget, spacer, divider, trash
        /// A group of apps, drawn like an iOS folder: a 2×2 of icons up to four apps, 3×3 beyond.
        case folder
        /// A slot that marks where apps that are running but not kept in the dock appear.
        case running
    }

    var id = UUID()
    var kind: Kind
    /// App: the bundle identifier. Widget: the widget's id.
    var ref = ""
    /// App only: where the app was when it was added, used when the bundle identifier can't be resolved.
    var path = ""
    /// Widget only: two tiles wide instead of one.
    var wide = false
    /// Folder only: its name, and the apps inside, in order.
    var name: String?
    var children: [DockItem]?

    static func app(bundleID: String, path: String) -> DockItem { DockItem(kind: .app, ref: bundleID, path: path) }
    static func folder(_ apps: [DockItem], name: String = "Folder") -> DockItem {
        DockItem(kind: .folder, name: name, children: apps)
    }
    static func widget(_ id: String, wide: Bool = false) -> DockItem { DockItem(kind: .widget, ref: id, wide: wide) }
}

/// A complete dock: how it looks, where it sits, what it does and what is on it.
struct DockProfile: Codable, Identifiable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case bar, islands, edge, bare
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bar: "Floating Bar"
            case .islands: "Islands"
            case .edge: "Edge Strip"
            case .bare: "Bare Tiles"
            }
        }
        var summary: String {
            switch self {
            case .bar: "One rounded glass bar that floats just off the screen edge."
            case .islands: "A separate glass capsule for each group; dividers split the groups."
            case .edge: "A strip that runs the full length of the screen edge."
            case .bare: "No bar at all: each tile sits on its own small plate."
            }
        }
    }

    enum Edge: String, Codable, CaseIterable, Identifiable {
        case bottom, left, right
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var isVertical: Bool { self != .bottom }
    }

    enum Alignment: String, Codable, CaseIterable, Identifiable {
        case start, center, end
        var id: String { rawValue }
        var title: String {
            switch self {
            case .start: "Start"
            case .center: "Centre"
            case .end: "End"
            }
        }
    }

    enum Glass: String, Codable, CaseIterable, Identifiable {
        case clear, frosted, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    /// Where running apps that aren't kept in the dock go when there is no Running Apps slot.
    enum RunningPlacement: String, Codable, CaseIterable, Identifiable {
        case end, afterApps
        var id: String { rawValue }
        var title: String { self == .end ? "At the end" : "After my apps" }
    }

    struct Features: Codable, Equatable {
        var runningPlacement = RunningPlacement.end
        var runningIndicators = true
        var showRunningApps = true
        var hoverLabels = true
        var magnify = false
        var badges = true
        var clickFrontAppHides = true
        var dropOnApps = true
        var autoHide = false
        var keepWindowsClear = true
        var windowPreviews = true
        /// Labels, glyphs and dots switch between light and dark to suit the wallpaper behind the dock.
        var adaptContrast = false
        /// Keyboard control: the dock's shortcut focuses it, and arrows, Return, Space and digits drive it.
        var keyboardControl = true
        /// An app's tile bounces while it opens.
        var launchBounce = true
        /// A tile hops when its app gains or raises a badge.
        var attentionBounce = true
        /// A mark on an app's tile when it has windows on other Spaces (numbered when the private-API setting is on).
        var spaceIndicators = false

        init() {}

        /// Missing switches take their defaults, so a profile saved by an older build still loads.
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            let base = Features()
            runningIndicators = (try? box.decode(Bool.self, forKey: .runningIndicators)) ?? base.runningIndicators
            showRunningApps = (try? box.decode(Bool.self, forKey: .showRunningApps)) ?? base.showRunningApps
            runningPlacement = (try? box.decode(RunningPlacement.self, forKey: .runningPlacement)) ?? base.runningPlacement
            hoverLabels = (try? box.decode(Bool.self, forKey: .hoverLabels)) ?? base.hoverLabels
            magnify = (try? box.decode(Bool.self, forKey: .magnify)) ?? base.magnify
            badges = (try? box.decode(Bool.self, forKey: .badges)) ?? base.badges
            clickFrontAppHides = (try? box.decode(Bool.self, forKey: .clickFrontAppHides)) ?? base.clickFrontAppHides
            dropOnApps = (try? box.decode(Bool.self, forKey: .dropOnApps)) ?? base.dropOnApps
            autoHide = (try? box.decode(Bool.self, forKey: .autoHide)) ?? base.autoHide
            keepWindowsClear = (try? box.decode(Bool.self, forKey: .keepWindowsClear)) ?? base.keepWindowsClear
            windowPreviews = (try? box.decode(Bool.self, forKey: .windowPreviews)) ?? base.windowPreviews
            adaptContrast = (try? box.decode(Bool.self, forKey: .adaptContrast)) ?? base.adaptContrast
            keyboardControl = (try? box.decode(Bool.self, forKey: .keyboardControl)) ?? base.keyboardControl
            launchBounce = (try? box.decode(Bool.self, forKey: .launchBounce)) ?? base.launchBounce
            attentionBounce = (try? box.decode(Bool.self, forKey: .attentionBounce)) ?? base.attentionBounce
            spaceIndicators = (try? box.decode(Bool.self, forKey: .spaceIndicators)) ?? base.spaceIndicators
        }
    }

    static let tileRange: ClosedRange<Double> = 32...72
    static let spacingRange: ClosedRange<Double> = 2...16

    var id = UUID()
    var name: String
    var style = Style.bar
    var edge = Edge.bottom
    var alignment = Alignment.center
    var glass = Glass.clear
    var tileSize: Double = 48
    var spacing: Double = 6
    var features = Features()
    /// The dock's pages, the first being the dock as it always was. Swiping on the dock turns to another.
    var pages: [[DockItem]] = [[]]
    /// The page being shown and edited. Not saved: a dock opens on its first page.
    var page = 0

    static let pageLimit = 8

    /// The tiles of the page in view. Everything that adds, moves or removes tiles works on this page.
    var items: [DockItem] {
        get { pages.indices.contains(page) ? pages[page] : [] }
        set { if pages.indices.contains(page) { pages[page] = newValue } }
    }

    /// Every tile on every page.
    var allItems: [DockItem] { pages.flatMap { $0 } }

    private enum CodingKeys: String, CodingKey {
        case id, name, style, edge, alignment, glass, tileSize, spacing, features, items, morePages
    }

    init(name: String, items: [DockItem] = []) {
        self.name = name
        self.pages = [items]
    }

    /// The first page is saved as `items`, as before, so an older build still reads the dock; the rest follow it.
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(name, forKey: .name)
        try box.encode(style, forKey: .style)
        try box.encode(edge, forKey: .edge)
        try box.encode(alignment, forKey: .alignment)
        try box.encode(glass, forKey: .glass)
        try box.encode(tileSize, forKey: .tileSize)
        try box.encode(spacing, forKey: .spacing)
        try box.encode(features, forKey: .features)
        try box.encode(pages.first ?? [], forKey: .items)
        try box.encode(Array(pages.dropFirst()), forKey: .morePages)
    }

    /// Every field is optional on disk except the name; anything missing or out of range is repaired.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? box.decode(UUID.self, forKey: .id)) ?? UUID()
        // A profile without a name isn't a profile: the entry is dropped rather than shown as an empty dock.
        name = try box.decode(String.self, forKey: .name)
        style = (try? box.decode(Style.self, forKey: .style)) ?? .bar
        edge = (try? box.decode(Edge.self, forKey: .edge)) ?? .bottom
        alignment = (try? box.decode(Alignment.self, forKey: .alignment)) ?? .center
        glass = (try? box.decode(Glass.self, forKey: .glass)) ?? .clear
        tileSize = (try? box.decode(Double.self, forKey: .tileSize)) ?? 48
        spacing = (try? box.decode(Double.self, forKey: .spacing)) ?? 6
        features = (try? box.decode(Features.self, forKey: .features)) ?? Features()
        // One unreadable tile doesn't cost the rest.
        pages = [((try? box.decode([Lossy<DockItem>].self, forKey: .items)) ?? []).compactMap(\.value)]
        let more = (try? box.decode([[Lossy<DockItem>]].self, forKey: .morePages)) ?? []
        pages += more.prefix(Self.pageLimit - 1).map { $0.compactMap(\.value) }
        repair()
    }

    /// Brings every value back into range and removes tiles that can't mean anything.
    mutating func repair() {
        name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if name.isEmpty { name = "Dock" }
        tileSize = tileSize.isFinite ? min(max(tileSize, Self.tileRange.lowerBound), Self.tileRange.upperBound) : 48
        spacing = spacing.isFinite ? min(max(spacing, Self.spacingRange.lowerBound), Self.spacingRange.upperBound) : 6
        var seen = Set<UUID>()
        var seenRefs = Set<String>()
        pages = Array(pages.prefix(Self.pageLimit))
        if pages.isEmpty { pages = [[]] }
        for index in pages.indices { pages[index] = Self.cleaned(pages[index], seen: &seen, seenRefs: &seenRefs) }
        page = min(max(page, 0), pages.count - 1)
    }

    /// One page's tiles with anything meaningless removed. `seen` and `seenRefs` span the whole dock, so an app or
    /// widget appears once across all its pages.
    private static func cleaned(_ list: [DockItem], seen: inout Set<UUID>, seenRefs: inout Set<String>) -> [DockItem] {
        var items = Array(list.filter { item in
            guard seen.insert(item.id).inserted else { return false }
            switch item.kind {
            case .app, .widget:
                guard !item.ref.isEmpty, item.ref.count < 1024, item.path.count < 2048 else { return false }
                return seenRefs.insert(item.kind.rawValue + ":" + item.ref).inserted
            case .trash:
                return seenRefs.insert("trash").inserted
            case .running:
                return seenRefs.insert("running").inserted
            case .spacer, .divider, .folder:
                return true
            }
        }.prefix(120))
        // A folder holds apps only, each once in the whole dock, and a folder with nothing in it goes.
        for index in items.indices where items[index].kind == .folder {
            let kept = (items[index].children ?? []).filter { child in
                guard child.kind == .app, !child.ref.isEmpty, child.ref.count < 1024, child.path.count < 2048,
                      seen.insert(child.id).inserted else { return false }
                return seenRefs.insert("app:" + child.ref).inserted
            }
            items[index].children = Array(kept.prefix(30))
            items[index].name = String((items[index].name ?? "Folder").trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
            if items[index].name?.isEmpty == true { items[index].name = "Folder" }
        }
        items.removeAll { $0.kind == .folder && ($0.children ?? []).isEmpty }
        return items
    }
}

/// Decodes a value if it can and carries nil if it can't, so one bad entry doesn't fail a whole list.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// A monitor Fluence has seen, recognised by its make and model.
struct DockDisplay: Codable, Identifiable, Equatable {
    /// "vendor-model", plus a serial number or a position when two of the same model are connected.
    var id: String
    var name: String
}

extension NSScreen {
    /// The Core Graphics id of this screen.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

/// Works out which remembered monitor each connected screen is.
enum DockDisplayIdentity {
    /// The connected screens with their identities. Two monitors of the same model are told apart by serial number
    /// when they report one, and otherwise by their order from left to right.
    @MainActor
    static func current() -> [(screen: NSScreen, display: DockDisplay)] {
        let screens = NSScreen.screens
        let models = screens.map { screen -> String in
            let id = screen.displayID
            return "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))"
        }
        return screens.enumerated().map { index, screen in
            let model = models[index]
            var key = model
            let twins = screens.indices.filter { models[$0] == model }
            if twins.count > 1 {
                let serial = CGDisplaySerialNumber(screen.displayID)
                let serials = Set(twins.map { CGDisplaySerialNumber(screens[$0].displayID) })
                if serial != 0, serials.count == twins.count {
                    key += "-s\(serial)"
                } else {
                    let ordered = twins.sorted { screens[$0].frame.minX != screens[$1].frame.minX
                        ? screens[$0].frame.minX < screens[$1].frame.minX : screens[$0].frame.minY < screens[$1].frame.minY }
                    key += "-n\((ordered.firstIndex(of: index) ?? 0) + 1)"
                }
            }
            var name = screen.localizedName
            if twins.count > 1, let place = twins.firstIndex(of: index) { name += " (\(place + 1))" }
            return (screen, DockDisplay(id: key, name: name))
        }
    }
}

/// Every dock profile, which monitor uses which, and the file they are kept in.
@MainActor
@Observable
final class DockProfileStore {
    static let shared = DockProfileStore()
    /// Stored in place of a profile id for a monitor that should have no dock.
    static let noDock = "none"

    private struct Saved: Codable {
        var version = 1
        var profiles: [DockProfile] = []
        var defaultProfile: UUID?
        var assignments: [String: String] = [:]
        var displays: [DockDisplay] = []

        init() {}

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? box.decode(Int.self, forKey: .version)) ?? 1
            profiles = ((try? box.decode([Lossy<DockProfile>].self, forKey: .profiles)) ?? []).compactMap(\.value)
            defaultProfile = try? box.decode(UUID.self, forKey: .defaultProfile)
            assignments = (try? box.decode([String: String].self, forKey: .assignments)) ?? [:]
            displays = ((try? box.decode([Lossy<DockDisplay>].self, forKey: .displays)) ?? []).compactMap(\.value)
        }
    }

    private(set) var profiles: [DockProfile] = []
    private(set) var defaultProfileID = UUID()
    /// Monitor id → profile id, or `noDock`.
    private(set) var assignments: [String: String] = [:]
    /// Every monitor seen so far, connected or not.
    private(set) var knownDisplays: [DockDisplay] = []
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// `--dock-store <file>` points a test copy at its own file, so testing never touches the real docks.
    init() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--dock-store"), args.indices.contains(index + 1) {
            fileURL = URL(fileURLWithPath: args[index + 1])
        } else {
            fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Fluence Launcher/Dock/profiles.json")
        }
        load()
    }

    // MARK: Loading and saving

    private func load() {
        var saved = Saved()
        if let data = try? Data(contentsOf: fileURL) {
            if data.count < 4_000_000, let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
                saved = decoded
            } else {
                // Unreadable: keep it beside the new file rather than lose it, and start again.
                let stamp = Int(Date().timeIntervalSince1970)
                let aside = fileURL.deletingLastPathComponent().appendingPathComponent("profiles.unreadable-\(stamp).json")
                try? FileManager.default.moveItem(at: fileURL, to: aside)
                NSLog("Fluence Dock: profiles file was unreadable; moved to %@", aside.lastPathComponent)
            }
        }
        var seen = Set<UUID>()
        profiles = saved.profiles.filter { seen.insert($0.id).inserted }.prefix(40).map { var p = $0; p.repair(); return p }
        let hadProfiles = !profiles.isEmpty
        if profiles.isEmpty { profiles = [DockDefaults.starterProfile()] }
        defaultProfileID = saved.defaultProfile.flatMap { id in profiles.contains { $0.id == id } ? id : nil } ?? profiles[0].id
        let valid = Set(profiles.map(\.id.uuidString))
        assignments = saved.assignments.filter { $0.key.count < 200 && ($0.value == Self.noDock || valid.contains($0.value)) }
        var seenDisplays = Set<String>()
        knownDisplays = saved.displays.filter { !$0.id.isEmpty && $0.id.count < 200 && seenDisplays.insert($0.id).inserted }.prefix(40).map { $0 }
        // What was on disk when the app started is kept as a backup before this session changes anything.
        if hadProfiles { DockBackups.record(snapshot(), in: backupDirectory, force: true) }
    }

    private func changed() {
        onChange?()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes at once. Called before the app quits so the last change isn't lost.
    func saveNow() {
        saveTask?.cancel()
        var saved = Saved()
        saved.profiles = profiles
        saved.defaultProfile = defaultProfileID
        saved.assignments = assignments
        saved.displays = knownDisplays
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(saved).write(to: fileURL, options: .atomic)
            DockBackups.record(snapshot(), in: backupDirectory, force: false)
        } catch {
            NSLog("Fluence Dock: couldn't save profiles: %@", error.localizedDescription)
        }
    }

    // MARK: Snapshots

    /// Where the rolling backups live, beside the profiles file.
    var backupDirectory: URL { fileURL.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true) }

    /// Everything that makes up the docks, for export and backup: the profiles, which monitor shows which, and the
    /// folder tiles the profiles refer to.
    func snapshot() -> DockLayoutSnapshot {
        let bar = DockBarController.shared
        var snapshot = DockLayoutSnapshot(profiles: profiles)
        snapshot.defaultProfile = defaultProfileID
        snapshot.assignments = assignments
        snapshot.displays = knownDisplays
        let used = Set(profiles.flatMap(\.allItems).filter { $0.kind == .widget && $0.ref.hasPrefix("folder:") }.map { String($0.ref.dropFirst("folder:".count)) })
        snapshot.folders = bar.folders().map(\.path).filter { used.contains($0) }
        snapshot.folderOptions = Dictionary(uniqueKeysWithValues: snapshot.folders.map { ($0, bar.options(for: URL(fileURLWithPath: $0))) })
        return snapshot
    }

    /// Puts a snapshot in place. Replacing swaps every profile and assignment; otherwise each profile is added beside
    /// the ones already here, under a fresh identity and an unused name. Returns the profile to show.
    @discardableResult
    func apply(_ snapshot: DockLayoutSnapshot, replacing: Bool) -> UUID? {
        let bar = DockBarController.shared
        // Folder tiles come back first, so the profiles that use them find them.
        for path in snapshot.folders {
            let url = URL(fileURLWithPath: path)
            guard bar.registerFolder(url) != nil else { continue }
            if let options = snapshot.folderOptions[path] { bar.setOptions(options, for: url) }
        }
        guard replacing else {
            var first: UUID?
            for profile in snapshot.profiles.prefix(max(0, 40 - profiles.count)) {
                let added = addProfile(named: profile.name, copying: profile)
                first = first ?? added.id
            }
            return first
        }
        var seen = Set<UUID>()
        let fresh = snapshot.profiles.filter { seen.insert($0.id).inserted }.prefix(40).map { var p = $0; p.repair(); return p }
        guard !fresh.isEmpty else { return nil }
        profiles = Array(fresh)
        defaultProfileID = snapshot.defaultProfile.flatMap { id in profiles.contains { $0.id == id } ? id : nil } ?? profiles[0].id
        let valid = Set(profiles.map(\.id.uuidString))
        assignments = snapshot.assignments.filter { $0.key.count < 200 && ($0.value == Self.noDock || valid.contains($0.value)) }
        var known = Set<String>()
        knownDisplays = (snapshot.displays + knownDisplays).filter { !$0.id.isEmpty && $0.id.count < 200 && known.insert($0.id).inserted }.prefix(40).map { $0 }
        changed()
        saveNow()
        return defaultProfileID
    }

    // MARK: Profiles

    func profile(_ id: UUID) -> DockProfile? { profiles.first { $0.id == id } }

    /// Changes one profile in place. Values are repaired before they are kept.
    // MARK: Pages

    func setPage(_ id: UUID, _ page: Int) { update(id) { $0.page = page } }

    /// Adds an empty page after the last and turns to it. Returns false at the page limit.
    @discardableResult
    func addPage(_ id: UUID) -> Bool {
        guard let profile = profile(id), profile.pages.count < DockProfile.pageLimit else { return false }
        update(id) { $0.pages.append([]); $0.page = $0.pages.count - 1 }
        return true
    }

    /// Removes the page in view if it is empty and isn't the only one.
    func removeEmptyPage(_ id: UUID) {
        update(id) { profile in
            guard profile.pages.count > 1, profile.items.isEmpty else { return }
            profile.pages.remove(at: profile.page)
            profile.page = min(profile.page, profile.pages.count - 1)
        }
    }

    /// Drops pages left empty after editing, apart from the first.
    func pruneEmptyPages(_ id: UUID) {
        update(id) { profile in
            let current = profile.pages.indices.contains(profile.page) ? profile.pages[profile.page] : []
            var kept = [profile.pages.first ?? []]
            kept += profile.pages.dropFirst().filter { !$0.isEmpty }
            profile.pages = kept
            profile.page = current.isEmpty && profile.page > 0 ? 0 : min(profile.page, kept.count - 1)
        }
    }

    func update(_ id: UUID, _ change: (inout DockProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var copy = profiles[index]
        change(&copy)
        copy.id = id
        copy.repair()
        guard copy != profiles[index] else { return }
        profiles[index] = copy
        changed()
    }

    @discardableResult
    func addProfile(named name: String, copying source: DockProfile? = nil) -> DockProfile {
        var profile = source ?? DockDefaults.starterProfile()
        profile.id = UUID()
        profile.name = uniqueName(name)
        func fresh(_ item: DockItem) -> DockItem {
            var copy = item
            copy.id = UUID()
            copy.children = item.children?.map(fresh)
            return copy
        }
        profile.pages = profile.pages.map { $0.map(fresh) }
        profile.repair()
        profiles.append(profile)
        changed()
        return profile
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, profile(id)?.name != trimmed else { return }
        let free = uniqueName(trimmed, ignoring: id)
        update(id) { $0.name = free }
    }

    /// Removes a profile. The last one can't be removed; monitors that used it fall back to the default.
    func delete(_ id: UUID) {
        guard profiles.count > 1, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.remove(at: index)
        if defaultProfileID == id { defaultProfileID = profiles[0].id }
        assignments = assignments.filter { $0.value != id.uuidString }
        changed()
    }

    func setDefault(_ id: UUID) {
        guard profile(id) != nil, defaultProfileID != id else { return }
        defaultProfileID = id
        changed()
    }

    private func uniqueName(_ wanted: String, ignoring: UUID? = nil) -> String {
        let base = String(wanted.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36))
        let taken = Set(profiles.filter { $0.id != ignoring }.map { $0.name.lowercased() })
        var name = base.isEmpty ? "Dock" : base
        var count = 2
        while taken.contains(name.lowercased()) {
            name = "\(base.isEmpty ? "Dock" : base) \(count)"
            count += 1
        }
        return name
    }

    // MARK: Monitors

    /// Remembers the connected monitors. Returns true when one is new.
    @discardableResult
    func remember(_ displays: [DockDisplay]) -> Bool {
        var changedAny = false
        for display in displays {
            if let index = knownDisplays.firstIndex(where: { $0.id == display.id }) {
                if knownDisplays[index].name != display.name { knownDisplays[index].name = display.name; changedAny = true }
            } else {
                knownDisplays.append(display)
                changedAny = true
            }
        }
        if changedAny { changed() }
        return changedAny
    }

    /// The profile a monitor shows, or nil when it is set to have no dock.
    func profile(forDisplay id: String) -> DockProfile? {
        let value = assignments[id]
        if value == Self.noDock { return nil }
        return value.flatMap(UUID.init(uuidString:)).flatMap(profile) ?? profile(defaultProfileID) ?? profiles.first
    }

    /// What Settings shows for a monitor: a profile id, `noDock`, or "" for "use the default".
    func assignment(forDisplay id: String) -> String { assignments[id] ?? "" }

    func assign(_ value: String, toDisplay id: String) {
        let clean = value.isEmpty ? nil : value
        guard assignments[id] != clean else { return }
        if let clean, clean != Self.noDock, UUID(uuidString: clean).flatMap(profile) == nil { return }
        assignments[id] = clean
        changed()
    }

    func forget(display id: String) {
        knownDisplays.removeAll { $0.id == id }
        assignments[id] = nil
        changed()
    }
}

/// What a brand-new profile holds: the apps from the macOS Dock with the Dock bar's widgets around them.
@MainActor
enum DockDefaults {
    static func starterProfile() -> DockProfile {
        let bar = DockBarController.shared
        let widgets = bar.allWidgets().filter { bar.isWidgetEnabled($0.id) }
        let left = widgets.filter { bar.side(for: $0) == .left }.map { DockItem.widget($0.id) }
        let right = widgets.filter { bar.side(for: $0) == .right }.map { DockItem.widget($0.id) }
        var items = left
        if !left.isEmpty { items.append(DockItem(kind: .divider)) }
        items += pinnedApps()
        if !right.isEmpty { items.append(DockItem(kind: .divider)) }
        items += right
        items.append(DockItem(kind: .trash))
        return DockProfile(name: "My Dock", items: items)
    }

    /// Finder, then the apps kept in the macOS Dock.
    static func pinnedApps() -> [DockItem] {
        var items = [DockItem.app(bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")]
        let entries = UserDefaults(suiteName: "com.apple.dock")?.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
        for entry in entries.prefix(60) {
            guard let tile = entry["tile-data"] as? [String: Any], let bundleID = tile["bundle-identifier"] as? String,
                  !bundleID.isEmpty, !items.contains(where: { $0.ref == bundleID }) else { continue }
            let file = (tile["file-data"] as? [String: Any])?["_CFURLString"] as? String
            let path = file.flatMap { URL(string: $0)?.path } ?? ""
            items.append(.app(bundleID: bundleID, path: path))
        }
        return items
    }
}
