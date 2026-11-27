import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum FDLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSLog("Fluence Dock: login item change failed: %@", "\(error)") }
    }
}

@MainActor
final class FDSettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let nav = FDNav()

    func show(page: FDPageID? = nil) {
        if let page { nav.page = page }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 780),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.minSize = NSSize(width: 820, height: 560)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("FluenceDockSettings")
            w.contentView = NSHostingView(rootView: FDSettingsRoot(nav: nav))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }
}

@MainActor
@Observable
final class FDNav {
    var page: FDPageID = .setup
    var search = ""
}

// MARK: - Root

struct FDSettingsRoot: View {
    let nav: FDNav
    private let store = FDStore.shared

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 214)
            Divider().opacity(0.4)
            detail
        }
        .background(.regularMaterial)
        .preferredColorScheme(.dark)
        .frame(minWidth: 820, minHeight: 560)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("Search settings…", text: Binding(get: { nav.search }, set: { nav.search = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            .padding(.horizontal, 12).padding(.top, 44).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(["DOCK", "WIDGETS", "PREVIEW PANELS", "INPUT", "ABOUT"], id: \.self) { group in
                        Text(group).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 4)
                        ForEach(FDPageID.allCases.filter { $0.group == group }) { page in
                            Button { nav.page = page; nav.search = "" } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: page.symbol).font(.system(size: 13)).frame(width: 20)
                                    Text(page.title).font(.system(size: 13, weight: nav.page == page ? .semibold : .regular))
                                    Spacer()
                                }
                                .foregroundStyle(nav.page == page && nav.search.isEmpty ? Color.white : Color.primary)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(nav.page == page && nav.search.isEmpty ? Color.accentColor : Color.clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).padding(.horizontal, 10)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(nav.search.isEmpty ? nav.page.title : "Search Results")
                .font(.system(size: 15, weight: .semibold)).padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if nav.search.isEmpty { pageBody(nav.page) } else { searchBody }
                }
                .padding(.horizontal, 20).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func pageBody(_ page: FDPageID) -> some View {
        switch page {
        case .setup: FDSetupPage(navigate: { nav.page = $0 })
        case .about: FDAboutPage()
        case .controlCenter:
            ForEach(FDPages.sections(.controlCenter)) { FDSectionView(section: $0, store: store) }
            FDCCEditors()
        case .stacks: FDStacksPage()
        case .marketplace: FDWidgetListPage(sideloadedOnly: false)
        case .installed: FDWidgetListPage(sideloadedOnly: true)
        case .apps:
            FDProfilesPage()
            ForEach(FDPages.sections(.apps)) { FDSectionView(section: $0, store: store) }
        default:
            ForEach(FDPages.sections(page)) { FDSectionView(section: $0, store: store) }
        }
    }

    private var searchBody: some View {
        let q = nav.search.lowercased()
        var hits: [(FDPageID, FDRowSpec)] = []
        for page in FDPageID.allCases {
            for section in FDPages.sections(page) {
                for row in section.rows where row.title.lowercased().contains(q) || row.desc.lowercased().contains(q) { hits.append((page, row)) }
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if hits.isEmpty {
                Text("No settings match “\(nav.search)”.").foregroundStyle(.secondary).padding(.top, 20)
            }
            ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.0.title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
                    FDCardRow(title: hit.1.title, desc: hit.1.desc, trailing: hit.1.content(store))
                }
            }
        }
    }
}

// MARK: - Setup

struct FDSetupPage: View {
    /// Opens a page of the dock settings: switches pages inside the dock settings window, or opens that window from elsewhere.
    let navigate: (FDPageID) -> Void
    /// Inside the main settings window the page already has its own header, so the hero's icon and title are left out.
    var embedded = false
    private let store = FDStore.shared
    @State private var cloned = false
    @State private var permsOpen = false

    var body: some View {
        let enabled = store.s.enabled
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                if !embedded {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 76, height: 76)
                    Text("Fluence Dock").font(.system(size: 26, weight: .semibold))
                }
                Text("Set up the dock by jumping straight to the settings that matter.").font(.system(size: 13)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Toggle(isOn: Binding(get: { enabled }, set: { FDController.shared.setEnabled($0) })) {
                        Text(enabled ? "Dock is on" : "Turn the dock on").font(.system(size: 13, weight: .medium))
                    }.toggleStyle(.switch)
                    Button("Review Permissions") { permsOpen.toggle() }.buttonStyle(.bordered)
                }.padding(.top, 4)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 24)
            .background(FDCardBackground())

            if let problem = FDController.shared.nativeDockProblem {
                FDNote(symbol: "exclamationmark.triangle", text: problem)
            }

            let ax = AXIsProcessTrusted()
            let screen = CGPreflightScreenCaptureAccess()
            let granted = (ax ? 1 : 0) + (screen ? 1 : 0)
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
                FDCardRow(title: "Permissions Overview", desc: "Review everything Fluence Dock can use. Window features ask once you turn them on.",
                          trailing: AnyView(HStack(spacing: 6) {
                    Image(systemName: granted == 2 ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(granted == 2 ? .green : .orange)
                    Text("\(granted) of 2 granted").font(.system(size: 12))
                    Image(systemName: permsOpen ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                }))
                .onTapGesture { permsOpen.toggle() }
                if permsOpen {
                    permRow("Accessibility", "Lets the dock read and control other apps' windows.", ok: ax, pane: "Privacy_Accessibility")
                    permRow("Screen Recording", "Lets window previews show live thumbnails.", ok: screen, pane: "Privacy_ScreenCapture")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Setup").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
                step(1, "doc.on.doc", "Clone your native Dock", "Copy the apps, folders, and files from your macOS Dock into your active profile so Fluence Dock feels familiar right away.",
                     cloned ? "Cloned" : "Clone") {
                    let items = FDNativeDock.cloneItems()
                    store.update(store.activeProfileID) { $0.items = items }
                    cloned = true
                }
                step(2, "dock.rectangle", "Decide how Fluence Dock fits", "Hide the native Dock only when you are ready to replace it. This changes Dock preferences and restarts the Dock process.", "Native Dock") { navigate(.placement) }
                step(3, "square.grid.2x2", "Build the dock", "Add pinned apps and folders, and make profiles for different work modes.", "Pinned Items") { navigate(.apps) }
                step(4, "paintbrush.pointed", "Choose the dock style", "Start with floating or taskbar style, then continue through Appearance for size, indicators, and background.", "Dock Style") { navigate(.appearance) }
                step(5, "square.and.arrow.down", "Edit the dock directly", "Drag dock items anytime to rearrange them. Drop a file on an app to open it, or on a folder to move it there.", "Interactions") { navigate(.interactions) }
            }
        }
    }

    private func permRow(_ title: String, _ desc: String, ok: Bool, pane: String) -> some View {
        FDCardRow(title: title, desc: desc, indent: 1, trailing: AnyView(HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(ok ? .green : .secondary)
            if !ok {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }.buttonStyle(.bordered)
            }
        }))
    }

    private func step(_ n: Int, _ symbol: String, _ title: String, _ desc: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Text("\(n)").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 20).background(Circle().fill(Color.accentColor.opacity(0.18)))
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(desc).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(label, action: action).buttonStyle(.bordered)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(FDCardBackground())
    }
}

// MARK: - Profiles & pinned items

struct FDProfilesPage: View {
    private let store = FDStore.shared
    @State private var editing = false
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var symbols = false

    private static let symbolChoices = ["house", "briefcase", "paintbrush", "desktopcomputer", "gamecontroller", "book", "music.note", "hammer", "graduationcap", "heart", "cart", "camera", "bolt", "leaf", "moon", "star", "globe", "terminal", "film", "pencil.and.outline"]

    var body: some View {
        let profile = store.profile(store.selectedProfileID) ?? store.active
        VStack(alignment: .leading, spacing: 6) {
            Text("Dock Profiles").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
            HStack(alignment: .top, spacing: 10) {
                profileList
                VStack(spacing: 6) {
                    header(profile)
                    FDCardRow(title: "Pinned Items", desc: "\(profile.items.filter { $0.kind != .separator && $0.kind != .spacer }.count) items", trailing: AnyView(
                        Button { editing.toggle() } label: { Label(editing ? "Done" : "Edit", systemImage: editing ? "checkmark" : "pencil").font(.system(size: 12, weight: .medium)) }
                            .buttonStyle(.borderedProminent)))
                    if editing { FDItemEditor(profileID: profile.id) }
                    FDNote(symbol: "info.circle", text: "Drag apps, files, or folders onto the dock to pin them. Everything is editable here too.")
                    FDCardRow(title: "Linked Apps", desc: "Apps that switch the dock to this profile while focused (needs AppSense below).", trailing: AnyView(
                        FDLinkedApps(profileID: profile.id)))
                    FDCardRow(title: "Custom Profile Icon", desc: "Use a custom image instead of an SF Symbol for this profile's icon", trailing: AnyView(HStack {
                        if profile.customIconPath != nil { Button("Remove") { store.update(profile.id) { $0.customIconPath = nil } }.buttonStyle(.bordered) }
                        Button("Choose…") { if let p = FDImagePicker.pick(profile.id, "icon") { store.update(profile.id) { $0.customIconPath = p } } }.buttonStyle(.bordered)
                    }))
                    FDCardRow(title: "Background Image", desc: "Custom image overlay on the dock background", trailing: AnyView(HStack {
                        if profile.backgroundImagePath != nil { Button("Remove") { store.update(profile.id) { $0.backgroundImagePath = nil } }.buttonStyle(.bordered) }
                        Button("Choose…") { if let p = FDImagePicker.pick(profile.id, "background") { store.update(profile.id) { $0.backgroundImagePath = p } } }.buttonStyle(.bordered)
                    }))
                    FDCardRow(title: "Duplicate Profile", desc: "Create a copy of this dock profile", trailing: AnyView(
                        Button("Duplicate") { store.duplicate(profile.id) }.buttonStyle(.bordered)))
                    if store.profiles.count > 1 {
                        FDCardRow(title: "Delete Profile", desc: "Remove this profile and its pinned items", trailing: AnyView(
                            Button("Delete", role: .destructive) { store.deleteProfile(profile.id) }.buttonStyle(.bordered)))
                    }
                }
            }
        }
    }

    private var profileList: some View {
        VStack(spacing: 4) {
            ForEach(store.profiles) { p in
                Button { store.selectedProfileID = p.id } label: {
                    HStack(spacing: 8) {
                        Image(systemName: p.symbol).frame(width: 18)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(p.name).font(.system(size: 13, weight: .semibold))
                            Text("\(p.items.filter { $0.kind != .separator && $0.kind != .spacer }.count) items").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if p.id == store.activeProfileID { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(store.selectedProfileID == p.id ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.03)))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button { store.addProfile() } label: {
                Label("Add Profile", systemImage: "plus").font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary.opacity(0.6)))
            }.buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .padding(8).frame(width: 190)
        .background(FDCardBackground(opacity: 0.04))
    }

    private func header(_ profile: FDProfile) -> some View {
        HStack(spacing: 10) {
            Button { symbols.toggle() } label: {
                Image(systemName: profile.symbol).font(.system(size: 15)).frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
            }.buttonStyle(.plain)
            .popover(isPresented: $symbols) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34)), count: 5), spacing: 6) {
                    ForEach(Self.symbolChoices, id: \.self) { s in
                        Button { store.update(profile.id) { $0.symbol = s }; symbols = false } label: {
                            Image(systemName: s).frame(width: 30, height: 30)
                        }.buttonStyle(.bordered)
                    }
                }.padding(12)
            }
            if renaming {
                TextField("Name", text: $nameDraft, onCommit: { commit(profile) }).textFieldStyle(.roundedBorder).frame(width: 180)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(profile.name).font(.system(size: 14, weight: .semibold))
                    Text(profile.id == store.activeProfileID ? "Active dock profile" : "Dock profile").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if profile.id != store.activeProfileID {
                Button("Use Now") { store.activeProfileID = profile.id }.buttonStyle(.bordered)
            }
            Button(renaming ? "Done" : "Rename") {
                if renaming { commit(profile) } else { nameDraft = profile.name; renaming = true }
            }.buttonStyle(.bordered)
            Toggle("", isOn: Binding(get: { profile.enabled }, set: { v in store.update(profile.id) { $0.enabled = v } }))
                .labelsHidden().toggleStyle(.switch).disabled(profile.id == store.activeProfileID)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(FDCardBackground())
    }

    private func commit(_ profile: FDProfile) {
        let t = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { store.update(profile.id) { $0.name = t } }
        renaming = false
    }
}

struct FDLinkedApps: View {
    let profileID: UUID
    private let store = FDStore.shared
    var body: some View {
        let ids = store.profile(profileID)?.linkedApps ?? []
        HStack(spacing: 6) {
            ForEach(ids, id: \.self) { id in
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                        .help("Click to unlink \(url.deletingPathExtension().lastPathComponent)")
                        .onTapGesture { store.update(profileID) { $0.linkedApps.removeAll { $0 == id } } }
                }
            }
            Button("Add App…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
                    store.update(profileID) { if !$0.linkedApps.contains(id) { $0.linkedApps.append(id) } }
                }
            }.buttonStyle(.bordered)
        }
    }
}

struct FDItemEditor: View {
    let profileID: UUID
    private let store = FDStore.shared

    var body: some View {
        let items = store.profile(profileID)?.items ?? []
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                Text("Nothing pinned yet. Add an app or folder, or drag one onto the dock.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            List {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        icon(item).frame(width: 24, height: 24)
                        Text(item.kind == .separator ? "— Separator —" : item.kind == .spacer ? "Spacer" : item.displayName).font(.system(size: 13))
                        Spacer()
                        Text(item.kind.rawValue.capitalized).font(.system(size: 11)).foregroundStyle(.secondary)
                        Button { store.update(profileID) { $0.items.removeAll { $0.id == item.id } } } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove")
                    }
                    .listRowBackground(Color.clear)
                }
                .onMove { from, to in store.update(profileID) { $0.items.move(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .frame(height: min(320, max(60, CGFloat(items.count) * 36 + 8)))
            HStack(spacing: 8) {
                Button { pick(.app) } label: { Label("Add App", systemImage: "plus") }
                Button { pick(.folder) } label: { Label("Add Folder", systemImage: "plus") }
                Button { pick(.file) } label: { Label("Add File", systemImage: "plus") }
                Button { add(FDItem(kind: .separator)) } label: { Label("Separator", systemImage: "plus") }
                Button { add(FDItem(kind: .spacer)) } label: { Label("Spacer", systemImage: "plus") }
                Button { addGroup() } label: { Label("App Group", systemImage: "plus") }
                Button { link() } label: { Label("Link", systemImage: "plus") }
            }.buttonStyle(.bordered).controlSize(.small)
        }
        .padding(12).background(FDCardBackground(opacity: 0.04))
    }

    @ViewBuilder private func icon(_ item: FDItem) -> some View {
        switch item.kind {
        case .group: Image(systemName: "square.stack.3d.up")
        case .separator: Image(systemName: "minus").foregroundStyle(.secondary)
        case .spacer: Image(systemName: "arrow.left.and.right").foregroundStyle(.secondary)
        case .link: Image(systemName: "link")
        default: if let p = item.path { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable() } else { Image(systemName: "questionmark") }
        }
    }

    private func addGroup() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.message = "Choose the apps to combine into one dock icon"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Name this group"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "Group"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var g = FDItem(kind: .group, label: field.stringValue)
        g.children = panel.urls.map { FDItem.app(at: $0) }
        add(g)
    }

    private func add(_ item: FDItem) { store.update(profileID) { $0.items.append(item) } }

    private func pick(_ kind: FDItem.Kind) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        switch kind {
        case .app: panel.allowedContentTypes = [.application]; panel.directoryURL = URL(fileURLWithPath: "/Applications")
        case .folder: panel.canChooseDirectories = true; panel.canChooseFiles = false
        default: panel.canChooseFiles = true
        }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            switch kind {
            case .app: add(.app(at: url))
            default: add(FDItem(kind: kind, path: url.path))
            }
        }
    }

    private func link() {
        let alert = NSAlert()
        alert.messageText = "Add a web link"
        alert.informativeText = "The link opens in your default browser."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "https://example.com"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.host != nil, ["http", "https"].contains(url.scheme ?? "") else { return }
        add(FDItem(kind: .link, url: url.absoluteString, label: url.host))
    }
}

// MARK: - About

struct FDAboutPage: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
            Text("Fluence Dock").font(.system(size: 24, weight: .semibold))
            Text("A floating dock with profiles, magnification and window previews, built into Fluence Launcher.").font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Export Setup…") {
                    let panel = NSSavePanel(); panel.nameFieldStringValue = "Fluence Dock Setup.json"
                    if panel.runModal() == .OK, let url = panel.url, let data = FDStore.shared.exportData() { try? data.write(to: url) }
                }.buttonStyle(.bordered)
                Button("Import Setup…") {
                    let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
                    if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
                        if !FDStore.shared.importData(data) { NSSound.beep() }
                    }
                }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40).background(FDCardBackground())
    }
}

// MARK: - Entry in Fluence's own Settings

struct FDLauncherPane: View {
    var body: some View {
        // A normal settings page: a form in the page style, so the sidebar and window layout are untouched.
        Form {
            Section {
                FDSetupPage(navigate: { FDController.shared.features.settingsWindow.show(page: $0) }, embedded: true)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            Section {
                Button("Open Dock Settings…") { FDController.shared.features.settingsWindow.show() }
            }
        }
        .formStyle(.settingsPage)
    }
}

/// Copies a chosen image into Application Support so the profile keeps working if the original moves.
@MainActor
enum FDImagePicker {
    static func pick(_ profile: UUID, _ kind: String) -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let src = panel.url else { return nil }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Fluence Launcher/DockImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(profile.uuidString)-\(kind).\(src.pathExtension)")
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: src, to: dest) } catch { return nil }
        return dest.path
    }
}
