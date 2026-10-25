import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Fluence Dock: turn the dock on, choose which profile each monitor shows, and shape each profile.
struct FluenceDockSettings: View {
    @State private var store = DockProfileStore.shared
    @State private var controller = FluenceDockController.shared
    @State private var apps = DockAppsModel.shared
    @AppStorage(FluenceDockController.enabledKey) private var enabled = false
    @State private var selected: UUID?
    @State private var nameDraft = ""
    @State private var confirmingDelete = false
    /// While a tile is being dragged the order is kept here and shown, and written to the profile once on drop.
    /// Writing each step would re-lay out the real dock and re-save the profile on every pass over a row.
    @State private var draft: [DockItem]?
    @State private var dragging: UUID?

    private var profile: DockProfile? {
        selected.flatMap(store.profile) ?? store.profile(store.defaultProfileID) ?? store.profiles.first
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use the Fluence Dock instead of the macOS Dock", isOn: $enabled)
                    .accessibilityIdentifier("fdock-enabled")
                    .onChange(of: enabled) { controller.apply() }
                LabeledContent("macOS Dock") {
                    Text(enabled && controller.appleDockProblem == nil ? "Hidden" : "Showing")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("fdock-apple-status")
                }
                if let problem = controller.appleDockProblem { Text(problem).font(.callout).foregroundStyle(.orange) }
            } footer: {
                Text("One switch for both docks. On: the Fluence Dock shows and the macOS Dock is hidden, by setting it to auto-hide with a delay so long it never appears. Off: the macOS Dock comes back with your own settings exactly as they were. The macOS Dock restarts each time, and it also comes back whenever Fluence Launcher quits. While the Fluence Dock is on, the widget bar beside the macOS Dock steps aside.")
            }

            displaysSection

            if let profile {
                profileSection(profile)
                lookSection(profile)
                featuresSection(profile)
                DockExtrasSettings(profileID: profile.id)
                tilesSection(profile)
            }
        }
        .formStyle(.settingsPage)
        .onAppear {
            if selected == nil { selected = store.defaultProfileID }
            nameDraft = profile?.name ?? ""
            if !enabled { controller.layoutForSettings() }
        }
        .onChange(of: selected) { nameDraft = profile?.name ?? "" }
    }

    // MARK: Monitors

    private var displaysSection: some View {
        Section {
            let connected = Set(controller.connected.map(\.id))
            ForEach(store.knownDisplays.sorted { connected.contains($0.id) && !connected.contains($1.id) }) { display in
                HStack {
                    Image(systemName: connected.contains(display.id) ? "display" : "display.trianglebadge.exclamationmark")
                        .foregroundStyle(connected.contains(display.id) ? .primary : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(display.name)
                        Text(connected.contains(display.id) ? "Connected" : "Not connected").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Profile for \(display.name)", selection: Binding(
                        get: { store.assignment(forDisplay: display.id) },
                        set: { store.assign($0, toDisplay: display.id) }
                    )) {
                        Text("Default (\(store.profile(store.defaultProfileID)?.name ?? "Dock"))").tag("")
                        ForEach(store.profiles) { Text($0.name).tag($0.id.uuidString) }
                        Divider()
                        Text("No Dock").tag(DockProfileStore.noDock)
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .accessibilityIdentifier("fdock-display-" + display.id)
                    if !connected.contains(display.id) {
                        Button { store.forget(display: display.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Forget \(display.name)")
                    }
                }
            }
            Picker("Default profile", selection: Binding(get: { store.defaultProfileID }, set: { store.setDefault($0) })) {
                ForEach(store.profiles) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("fdock-default-profile")
        } header: {
            Text("Displays")
        } footer: {
            Text("Each monitor is remembered by its make and model and shows the profile chosen here whenever it is connected. A monitor that hasn't been given one uses the default profile.")
        }
    }

    // MARK: Profiles

    private func profileSection(_ profile: DockProfile) -> some View {
        Section {
            Picker("Profile", selection: Binding(get: { profile.id }, set: { selected = $0 })) {
                ForEach(store.profiles) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("fdock-profile")
            LabeledContent("Name") {
                TextField("Name", text: $nameDraft)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit { commitName(profile) }
                    .accessibilityIdentifier("fdock-profile-name")
            }
            HStack {
                Button("New Profile") { selected = store.addProfile(named: "New Dock").id }
                    .accessibilityIdentifier("fdock-profile-new")
                Button("Duplicate") { selected = store.addProfile(named: profile.name + " Copy", copying: profile).id }
                    .accessibilityIdentifier("fdock-profile-duplicate")
                Spacer()
                Button("Edit on the Dock") { controller.setEditing(profile.id) }
                    .disabled(!enabled || !controller.connectedProfiles.contains(profile.id))
                    .accessibilityIdentifier("fdock-profile-edit")
                Button("Delete…", role: .destructive) { confirmingDelete = true }
                    .disabled(store.profiles.count < 2)
                    .accessibilityIdentifier("fdock-profile-delete")
            }
            .confirmationDialog("Delete “\(profile.name)”?", isPresented: $confirmingDelete) {
                Button("Delete Profile", role: .destructive) {
                    store.delete(profile.id)
                    selected = store.defaultProfileID
                }
                    .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("fdock-profile-delete-confirm")
            } message: {
                Text("Monitors that use it go back to the default profile. This can't be undone.")
            }
        } header: {
            Text("Profile")
        } footer: {
            Text("Everything below belongs to this profile: its look, what it does, and its tiles.")
        }
    }

    private func commitName(_ profile: DockProfile) {
        store.rename(profile.id, to: nameDraft)
        nameDraft = store.profile(profile.id)?.name ?? nameDraft
    }

    // MARK: Look

    private func lookSection(_ profile: DockProfile) -> some View {
        Section {
            Picker("Style", selection: binding(profile, \.style)) {
                ForEach(DockProfile.Style.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("fdock-style")
            Text(profile.style.summary).font(.callout).foregroundStyle(.secondary)
            Picker("Glass", selection: binding(profile, \.glass)) {
                ForEach(DockProfile.Glass.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("fdock-glass")
            Picker("Screen edge", selection: binding(profile, \.edge)) {
                ForEach(DockProfile.Edge.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("fdock-edge")
            Picker("Position along the edge", selection: binding(profile, \.alignment)) {
                ForEach(DockProfile.Alignment.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("fdock-alignment")
            HStack {
                Text("Tile size").frame(width: 130, alignment: .leading)
                Slider(value: binding(profile, \.tileSize), in: DockProfile.tileRange, step: 2)
                    .accessibilityIdentifier("fdock-tile-size")
                Text("\(Int(profile.tileSize)) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
            HStack {
                Text("Spacing").frame(width: 130, alignment: .leading)
                Slider(value: binding(profile, \.spacing), in: DockProfile.spacingRange, step: 1)
                    .accessibilityIdentifier("fdock-spacing")
                Text("\(Int(profile.spacing)) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
        } header: {
            Text("Look & Layout")
        } footer: {
            Text("On the left or right edge, wide widgets show at standard size. If the tiles don't fit the screen, they all shrink together.")
        }
    }

    // MARK: Features

    private func featuresSection(_ profile: DockProfile) -> some View {
        Section {
            Toggle("Dot under running apps", isOn: binding(profile, \.features.runningIndicators))
                .accessibilityIdentifier("fdock-feature-running")
            Toggle("Show running apps that aren't in the dock", isOn: binding(profile, \.features.showRunningApps))
                .accessibilityIdentifier("fdock-feature-unpinned")
            if profile.features.showRunningApps {
                Picker("Place running apps", selection: binding(profile, \.features.runningPlacement)) {
                    ForEach(DockProfile.RunningPlacement.allCases) { Text($0.title).tag($0) }
                }
                .disabled(profile.items.contains { $0.kind == .running })
                .help(profile.items.contains { $0.kind == .running }
                      ? "This dock has a Running Apps slot, which decides the place."
                      : "Or add a Running Apps slot under Tiles to put them anywhere.")
                .accessibilityIdentifier("fdock-feature-running-placement")
            }
            Toggle("Adapt contrast to wallpaper", isOn: binding(profile, \.features.adaptContrast))
                .disabled(profile.glass != .clear)
                .help(profile.glass == .clear
                      ? "Labels, glyphs and dots switch between light and dark to suit the wallpaper behind the dock. Dynamic and aerial wallpapers keep the normal look."
                      : "Only the Clear glass shows the wallpaper through it.")
                .accessibilityIdentifier("fdock-feature-contrast")
            Toggle("Name label under the pointer", isOn: binding(profile, \.features.hoverLabels))
                .accessibilityIdentifier("fdock-feature-labels")
            Toggle("Window previews when the pointer rests on a running app", isOn: binding(profile, \.features.windowPreviews))
                .accessibilityIdentifier("fdock-feature-previews")
            Toggle("Magnify icons towards the pointer", isOn: binding(profile, \.features.magnify))
                .accessibilityIdentifier("fdock-feature-magnify")
            Toggle("Unread badges on apps", isOn: binding(profile, \.features.badges))
                .accessibilityIdentifier("fdock-feature-badges")
            Toggle("Clicking the front app hides it", isOn: binding(profile, \.features.clickFrontAppHides))
                .accessibilityIdentifier("fdock-feature-clickhide")
            Toggle("Drop files on an app to open them", isOn: binding(profile, \.features.dropOnApps))
                .accessibilityIdentifier("fdock-feature-drop")
            Toggle("Keep windows above the dock", isOn: binding(profile, \.features.keepWindowsClear))
                .accessibilityIdentifier("fdock-feature-clear")
                .disabled(profile.features.autoHide)
            if profile.features.keepWindowsClear, !profile.features.autoHide, !AXIsProcessTrusted() {
                HStack {
                    Label("Needs Accessibility access to resize other apps' windows", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Spacer()
                    Button("Open Accessibility Settings") { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
                }
            }
            Toggle("Hide the dock until the pointer reaches its edge", isOn: binding(profile, \.features.autoHide))
                .accessibilityIdentifier("fdock-feature-autohide")
        } header: {
            Text("Features")
        } footer: {
            Text("A zoomed or tiled window that reaches the dock's screen edge is trimmed to stop just above the dock; windows you place elsewhere, and full-screen windows, are left alone. A dock that hides itself leaves the whole screen to windows. Badges are read from the macOS Dock, which needs the Accessibility permission. Name labels appear on a dock at the bottom; on the sides they show as tooltips.")
        }
    }

    // MARK: Tiles

    private func tilesSection(_ profile: DockProfile) -> some View {
        let widgets = Dictionary(DockBarController.shared.allWidgets().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Section {
            if profile.items.isEmpty { Text("This dock is empty. Add something below.").foregroundStyle(.secondary) }
            ForEach(shown(profile).items) { item in
                tileRow(item, in: profile, widgets: widgets)
            }
            Menu("Add Tile") {
                Button("App…") { DockAppPicker.pick { item in store.update(profile.id) { $0.items.append(item) } } }
                Menu("Widget") {
                    let free = DockBarController.shared.allWidgets().filter { widget in
                        !profile.items.contains { $0.kind == .widget && $0.ref == widget.id }
                    }
                    if free.isEmpty { Text("Every widget is already on this dock") }
                    ForEach(free) { widget in
                        Button { store.update(profile.id) { $0.items.append(.widget(widget.id)) } } label: {
                            Label(widget.title, systemImage: widget.symbol)
                        }
                    }
                }
                Button("Spacer") { store.update(profile.id) { $0.items.append(DockItem(kind: .spacer)) } }
                Button("Divider") { store.update(profile.id) { $0.items.append(DockItem(kind: .divider)) } }
                if !profile.items.contains(where: { $0.kind == .trash }) {
                    Button("Trash") { store.update(profile.id) { $0.items.append(DockItem(kind: .trash)) } }
                }
                if !profile.items.contains(where: { $0.kind == .running }) {
                    Button("Running Apps Slot") { store.update(profile.id) { $0.items.append(DockItem(kind: .running)) } }
                }
                Divider()
                Button("Apps from the macOS Dock") {
                    store.update(profile.id) { $0.items += DockDefaults.pinnedApps() }
                }
            }
            .accessibilityIdentifier("fdock-add-tile")
        } header: {
            Text("Tiles")
        } footer: {
            Text("Listed from the start of the dock to the end. Drag a row onto another to move it. A widget is one tile wide or two. The Running Apps slot is where apps that are open but not kept in the dock appear. Folders and widget packages are managed on the Dock Bar page.")
        }
        // A drop anywhere on the list lands where the tile is shown; one outside it is a cancel.
        .onDrop(of: [.plainText], delegate: TileDropDelegate(target: nil, profile: profile.id, store: store,
                                                               draft: $draft, dragging: $dragging))
    }

    /// The profile as the list shows it: with the order being dragged, if there is one.
    private func shown(_ profile: DockProfile) -> DockProfile {
        guard let draft else { return profile }
        var copy = profile
        copy.items = draft
        return copy
    }

    private func tileRow(_ item: DockItem, in profile: DockProfile, widgets: [String: DockWidget]) -> some View {
        let name = tileName(item, widgets: widgets)
        let isDragged = dragging == item.id
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            tileIcon(item, widgets: widgets).frame(width: 24, height: 24)
            Text(name).lineLimit(1)
            if item.kind == .widget, widgets[item.ref] == nil {
                Text("Unavailable").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            if item.kind == .widget {
                Picker("Size of \(name)", selection: Binding(
                    get: { item.wide },
                    set: { wide in store.update(profile.id) { p in
                        if let index = p.items.firstIndex(where: { $0.id == item.id }) { p.items[index].wide = wide }
                    } }
                )) {
                    Text("Standard").tag(false)
                    Text("Wide").tag(true)
                }
                .labelsHidden()
                .frame(width: 110)
                .accessibilityIdentifier("fdock-tile-size-" + item.ref)
            }
            Button { store.update(profile.id) { $0.items.removeAll { $0.id == item.id } } } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(name)")
                .accessibilityIdentifier("fdock-tile-remove-" + item.id.uuidString)
        }
        // The row being carried leaves a slot where it will land: outlined, tinted, its contents faded.
        .opacity(isDragged ? 0.35 : 1)
        .background {
            if isDragged {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .padding(-4)
            }
        }
        .contentShape(Rectangle())
        .onDrag {
            dragging = item.id
            draft = profile.items
            // If it is let go over nothing, the list goes back to how it was.
            Task { @MainActor in
                while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(80)) }
                try? await Task.sleep(for: .milliseconds(400))
                if dragging == item.id { withAnimation(FluenceMotion.swap) { dragging = nil; draft = nil } }
            }
            return NSItemProvider(object: item.id.uuidString as NSString)
        } preview: {
            HStack(spacing: 10) {
                tileIcon(item, widgets: widgets).frame(width: 24, height: 24)
                Text(name).font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5))
        }
        .onDrop(of: [.plainText], delegate: TileDropDelegate(target: item.id, profile: profile.id, store: store,
                                                              draft: $draft, dragging: $dragging))
        .contextMenu {
            Button("Move Earlier") { move(item, by: -1, in: profile) }
            Button("Move Later") { move(item, by: 1, in: profile) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityAction(named: "Move Earlier") { move(item, by: -1, in: profile) }
        .accessibilityAction(named: "Move Later") { move(item, by: 1, in: profile) }
    }

    private func move(_ item: DockItem, by offset: Int, in profile: DockProfile) {
        store.update(profile.id) { p in
            guard let index = p.items.firstIndex(where: { $0.id == item.id }), p.items.indices.contains(index + offset) else { return }
            p.items.swapAt(index, index + offset)
        }
    }

    private func tileName(_ item: DockItem, widgets: [String: DockWidget]) -> String {
        switch item.kind {
        case .app: apps.name(for: item)
        case .widget: widgets[item.ref]?.title ?? item.ref
        case .spacer: "Spacer"
        case .divider: "Divider"
        case .trash: "Trash"
        case .running: "Running Apps"
        case .folder: item.name ?? "Folder"
        }
    }

    @ViewBuilder
    private func tileIcon(_ item: DockItem, widgets: [String: DockWidget]) -> some View {
        switch item.kind {
        case .app: Image(nsImage: apps.icon(for: item)).resizable().scaledToFit()
        case .widget: Image(systemName: widgets[item.ref]?.symbol ?? "questionmark.square.dashed")
        case .spacer: Image(systemName: "arrow.left.and.right").foregroundStyle(.secondary)
        case .divider: Image(systemName: "line.diagonal").foregroundStyle(.secondary)
        case .trash: Image(systemName: "trash")
        case .running: Image(systemName: "square.stack").foregroundStyle(Color.accentColor)
        case .folder: Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
        }
    }

    private func binding<Value>(_ profile: DockProfile, _ keyPath: WritableKeyPath<DockProfile, Value>) -> Binding<Value> {
        Binding(get: { store.profile(profile.id)?[keyPath: keyPath] ?? profile[keyPath: keyPath] },
                set: { value in store.update(profile.id) { $0[keyPath: keyPath] = value } })
    }
}

/// Reorders the list as a tile is dragged over it, so rows slide out of the way and the slot shows where it lands.
private struct TileDropDelegate: DropDelegate {
    /// The row the pointer is over, or nil for the list as a whole.
    let target: UUID?
    let profile: UUID
    let store: DockProfileStore
    @Binding var draft: [DockItem]?
    @Binding var dragging: UUID?

    func dropEntered(info: DropInfo) {
        guard let target, let dragging, dragging != target, var list = draft,
              let from = list.firstIndex(where: { $0.id == dragging }),
              let to = list.firstIndex(where: { $0.id == target }) else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.12)) {
            list.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            draft = list
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard let list = draft else { return false }
        // The tiles are written once, in the order shown.
        store.update(profile) { $0.items = list }
        withAnimation(FluenceMotion.swap) {
            dragging = nil
            draft = nil
        }
        return true
    }
}

extension SettingsPane {
    @MainActor static let fluenceDock = SettingsPane(
        id: "fluence-dock", title: "Fluence Dock", symbol: "dock.arrow.up.rectangle", tint: .teal,
        subtitle: "Your own dock: profiles, styles and a dock for each display.",
        content: { AnyView(FluenceDockSettings()) }
    )
}
