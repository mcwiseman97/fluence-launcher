import SwiftUI
import UniformTypeIdentifiers

struct RadialSettings: View {
    @AppStorage(RadialModel.enabledKey) private var enabled = true
    @AppStorage(RadialModel.triggerKey) private var fourFinger = true
    @AppStorage(RadialModel.fingerCountKey) private var fingerCount = 4
    @AppStorage(RadialModel.flickKey) private var flick = false
    @State private var importProblem: String?
    @State private var newSetName = ""
    @State private var model = RadialModel.shared
    @State private var ring = RadialModel.Ring.inner
    @State private var trusted = AXIsProcessTrusted()

    private var ids: [String] { model.ids(ring) }
    private var actions: [RadialAction] { model.resolved(ids) }

    var body: some View {
        Form {
            Section {
                Toggle("Enable the radial menu", isOn: $enabled)
                    .accessibilityIdentifier("radial-enable")
                Toggle("Open it with a multi-finger click on the trackpad", isOn: $fourFinger)
                    .disabled(!enabled)
                    .accessibilityIdentifier("radial-trigger")
                Picker("Fingers", selection: $fingerCount) {
                    Text("Three").tag(3)
                    Text("Four").tag(4)
                }
                .pickerStyle(.segmented)
                .disabled(!enabled || !fourFinger)
                .accessibilityIdentifier("radial-fingers-choice")
                Toggle("Flick to choose", isOn: $flick)
                    .disabled(!enabled || !fourFinger)
                    .accessibilityIdentifier("radial-flick")
                LabeledContent("Mouse button") {
                    HStack(spacing: 8) {
                        if model.learningMouseButton {
                            Text("Press the button you want…").foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelLearning(); RadialMenuController.shared.sync() }
                        } else {
                            Text(model.mouseButton.map { "Button \($0 + 1)" } ?? "Not set")
                                .foregroundStyle(model.mouseButton == nil ? Color.secondary : Color.primary)
                                .accessibilityIdentifier("radial-mouse-button")
                            Button(model.mouseButton == nil ? "Set…" : "Change…") {
                                model.learnMouseButton()
                                RadialMenuController.shared.sync()
                            }
                            .accessibilityIdentifier("radial-mouse-learn")
                            if model.mouseButton != nil {
                                Button("Clear") { model.mouseButton = nil; RadialMenuController.shared.sync() }
                                    .accessibilityIdentifier("radial-mouse-clear")
                            }
                        }
                    }
                }
                .disabled(!enabled)
                LabeledContent("Try it") {
                    Button("Show It Now") { RadialMenuController.shared.open(at: NSEvent.mouseLocation) }
                        .disabled(!enabled)
                        .accessibilityIdentifier("radial-show")
                }
            } footer: {
                Text("Click with three or four fingers (your choice above), or press your chosen mouse button, to open the ring where the pointer is. Move onto a slice and let go, or click it, to run it. With Flick to choose, keep the finger click held, flick toward a slice and let go to pick it without waiting. The mouse button toggles it: press again, Esc, or click the hub to close. For an MX Master, use the thumb button; if nothing registers, assign it in Logi Options+ to a plain button such as Middle Click or Button 6 first.")
            }

            Section {
                LabeledContent("Trackpad") {
                    Text(TrackpadTouches.shared.deviceCount > 0 ? "Detected" : "Not detected yet")
                        .foregroundStyle(TrackpadTouches.shared.deviceCount > 0 ? Color.green : Color.secondary)
                }
                LabeledContent("Fingers on the trackpad") {
                    // Put your fingers down to check they are counted; the menu opens on a click with the chosen number.
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text("\(TrackpadTouches.shared.fingers)").monospacedDigit()
                            .accessibilityIdentifier("radial-fingers")
                    }
                }
                LabeledContent("Accessibility") {
                    if trusted {
                        Text("Allowed").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                        }
                    }
                }
            } header: {
                Text("Status")
            } footer: {
                Text(trusted
                     ? "The opening click is swallowed, so it doesn't also land on what is under the pointer."
                     : "Without Accessibility the menu still opens, but the click also reaches the app under the pointer.")
            }

            Section {
                setPicker
                if let set = model.editingSet { setDetails(set) }
            } header: {
                Text("Sets")
            } footer: {
                Text("The default set opens everywhere. A set for particular apps opens instead of it while one of those apps is in front. Sets can be exported to share and imported back; nothing in an imported set runs on its own.")
            }

            Section {
                Picker("Ring", selection: $ring) {
                    ForEach(RadialModel.Ring.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("radial-ring")

                HStack(alignment: .top, spacing: 18) {
                    RadialMenuView(inner: model.resolved(model.ids(.inner)), outer: model.resolved(model.ids(.outer)), size: 230)
                        .frame(width: 230, height: 230)
                        .padding(.vertical, 6)
                    VStack(spacing: 4) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { position, action in
                            row(action, position: position)
                        }
                        HStack {
                            Menu("Add Segment") {
                                let existing = Set(ids)
                                let groups = Dictionary(grouping: model.catalog.filter { !existing.contains($0.id) }, by: \.group)
                                ForEach(groups.keys.sorted(), id: \.self) { group in
                                    Menu(group) {
                                        ForEach(groups[group] ?? []) { item in
                                            Button { model.add(item.id, to: ring) } label: { Label(item.title, systemImage: item.symbol) }
                                        }
                                    }
                                }
                            }
                            .disabled(ids.count >= RadialModel.allowed.upperBound)
                            .fixedSize()
                            .accessibilityIdentifier("radial-add")
                            Spacer()
                            Button("Reset Ring") { model.reset(ring) }
                                .accessibilityIdentifier("radial-reset")
                        }
                        .padding(.top, 6)
                    }
                }
                .frame(minHeight: 250, alignment: .top)
            } header: {
                Text("Layout: \(model.editingSet?.name ?? "Default")")
            } footer: {
                Text("Each ring holds \(RadialModel.allowed.lowerBound) to \(RadialModel.allowed.upperBound) slices, starting at the top and going clockwise. Drag a row to reorder it. Slices marked with ▸ in the Add menu's “Sub-rings” group open a fan of slices when you point at them in the outer ring (click the slice to pin the fan open, click it again or press Esc to let go): window layouts, switches, scenes, running apps, dock widgets, or “Here”, which offers actions for the text you have selected, Finder's selection, and the window in front. Switches and counts (Keep Awake, Dark Mode, Mute, Timers, Shelf…) show their state on the slice.")
            }
        }
        .formStyle(.settingsPage)
        .onAppear { trusted = AXIsProcessTrusted() }
    }

    private func row(_ action: RadialAction, position: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(action.title).lineLimit(1)
            Spacer(minLength: 6)
            Button { model.move(action.id, in: ring, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(position == 0)
                .accessibilityLabel("Move \(action.title) earlier")
            Button { model.move(action.id, in: ring, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(position == actions.count - 1)
                .accessibilityLabel("Move \(action.title) later")
            Button { model.remove(action.id, from: ring) } label: { Image(systemName: "trash") }
                .disabled(ids.count <= RadialModel.allowed.lowerBound)
                .accessibilityLabel("Remove \(action.title)")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3).padding(.horizontal, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .draggable(action.id)
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first else { return false }
            model.move(moved, onto: action.id, in: ring)
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("radial-row-\(ring == .inner ? 0 : 1)-\(position)")
    }

    // MARK: Sets

    private var setPicker: some View {
        HStack(spacing: 8) {
            Picker("Editing", selection: Binding(get: { model.editingSetID }, set: { model.editingSetID = $0 })) {
                Text("Default").tag(UUID?.none)
                ForEach(model.sets) { Text($0.name).tag(Optional($0.id)) }
            }
            .accessibilityIdentifier("radial-set-picker")
            Menu {
                Button("New Set for Apps…") { newSetName = ""; createSet() }
                if model.editingSet != nil {
                    Button("Duplicate This Set") {
                        if let set = model.editingSet, let id = model.addSet(named: set.name + " Copy", copying: set) { model.editingSetID = id }
                    }
                }
                Divider()
                Button("Export This Set…") { exportSet() }
                Button("Import a Set…") { importSet() }
                if let set = model.editingSet {
                    Divider()
                    Button("Delete This Set", role: .destructive) { model.deleteSet(set.id) }
                }
            } label: { Label("Sets", systemImage: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("radial-set-menu")
        }
        .alert("Couldn't import that set", isPresented: Binding(get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importProblem ?? "") }
    }

    private func setDetails(_ set: RadialSet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: Binding(get: { set.name }, set: { model.renameSet(set.id, to: $0) }))
                .accessibilityIdentifier("radial-set-name")
            Text("Used in these apps").font(.callout).foregroundStyle(.secondary)
            if set.apps.isEmpty {
                Text("None yet. Add the apps this set belongs to.").font(.callout).foregroundStyle(.tertiary)
            }
            ForEach(set.apps, id: \.self) { bundleID in
                HStack(spacing: 8) {
                    Image(nsImage: appIcon(bundleID)).resizable().frame(width: 20, height: 20)
                    Text(appName(bundleID))
                    Spacer()
                    Button { model.unassign(app: bundleID, from: set.id) } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .accessibilityLabel("Stop using this set in \(appName(bundleID))")
                }
            }
            Button { addApps(to: set.id) } label: { Label("Add an app…", systemImage: "plus") }
                .accessibilityIdentifier("radial-set-add-app")
        }
    }

    private func createSet() {
        guard let id = model.addSet(named: "New Set") else { return }
        model.editingSetID = id
    }

    private func addApps(to id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { if let bundleID = Bundle(url: url)?.bundleIdentifier { model.assign(app: bundleID, to: id) } }
    }

    private func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func appIcon(_ bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    private func exportSet() {
        guard let data = model.exportData(of: model.editingSet) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(model.editingSet?.name ?? "Default") radial set.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func importSet() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 64_000,
              let data = try? Data(contentsOf: url) else { importProblem = "That file is too large or can't be read."; return }
        do { model.editingSetID = try model.importSet(data) } catch { importProblem = error.localizedDescription }
    }
}

extension SettingsPane {
    @MainActor static let radial = SettingsPane(
        id: "radial", title: "Radial Menu", symbol: "circle.hexagongrid", tint: .pink,
        group: "Launcher", subtitle: "A ring of actions at the pointer, opened with a three- or four-finger click.",
        content: { AnyView(RadialSettings()) }
    )
}
