import AppKit
import SwiftUI
import VehlaDockWidgetSDK

/// Settings → Dock Bar: turn the widget bar on, and choose which widgets show on which side of the Dock.
struct DockBarSettings: View {
    @State private var controller = DockBarController.shared
    @State private var monitor = DockMonitor.shared
    @AppStorage(DockBarController.enabledKey) private var enabled = false
    @State private var revision = 0
    @State private var host = ExternalDockWidgetHost.shared
    @State private var installMessage: String?

    var body: some View {
        let _ = revision
        Form {
            Section {
                Toggle("Show the Dock bar", isOn: $enabled)
                    .accessibilityIdentifier("dockbar-enabled")
                    .onChange(of: enabled) { controller.apply() }
                if FluenceDockController.shared.isEnabled {
                    Label("Paused while the Fluence Dock is on; its widgets show there instead.", systemImage: "pause.circle")
                        .foregroundStyle(.secondary)
                }
                if enabled {
                    LabeledContent("Status") { statusLabel }
                    if controller.status == .needsAccessibility {
                        Button("Open Accessibility Settings") { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
                            .accessibilityIdentifier("dockbar-open-settings")
                    }
                }
            } footer: {
                Text("Adds widgets beside the macOS Dock at the same height. The bar follows the Dock: it moves when apps are added or removed, and hides while the Dock is hidden. It needs the Accessibility permission to see where the Dock is, and works with the Dock at the bottom of the screen.")
            }

            Section {
                ForEach(host.packages) { package in packageRow(package) }
                LabeledContent("Add a package") {
                    HStack {
                        Button("Open Folder") {
                            try? FileManager.default.createDirectory(at: ExternalDockWidgetHost.directory, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(ExternalDockWidgetHost.directory)
                        }
                        Button("Install…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.prompt = "Install"
                            panel.message = "Choose a widget package folder (it contains extension.json)."
                            guard panel.runModal() == .OK, let url = panel.url else { return }
                            do {
                                installMessage = "Copied “\(try host.install(from: url))”. Approve it below to load it."
                            } catch {
                                installMessage = "That folder isn't a Dock widget package: \(error.localizedDescription)"
                            }
                            revision += 1
                        }
                        .accessibilityIdentifier("dockbar-install-package")
                    }
                }
                if let installMessage { Text(installMessage).font(.callout).foregroundStyle(.secondary) }
            } header: {
                Text("Widget Packages")
            } footer: {
                Text("Packages built with the Dock widget SDK (or for Vehla) load from here. A package is native code that runs inside Fluence Launcher with its permissions, so it only loads after you approve it, and asks again if its code changes.")
            }

            ForEach([DockWidget.Side.left, .right], id: \.self) { side in
                Section {
                    let group = controller.allWidgets().filter { controller.side(for: $0) == side }
                    if group.isEmpty {
                        Text("No widgets on this side.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(group.enumerated()), id: \.element.id) { position, widget in
                        HStack {
                            Label(widget.title, systemImage: widget.symbol)
                            Spacer()
                            Button { controller.moveWidget(widget.id, by: -1); revision += 1 } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless)
                                .disabled(position == 0)
                                .accessibilityLabel("Move \(widget.title) toward the Dock")
                                .accessibilityIdentifier("dockbar-up-" + widget.id)
                            Button { controller.moveWidget(widget.id, by: 1); revision += 1 } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless)
                                .disabled(position == group.count - 1)
                                .accessibilityLabel("Move \(widget.title) away from the Dock")
                                .accessibilityIdentifier("dockbar-down-" + widget.id)
                            Picker("Side", selection: sideBinding(widget)) {
                                Text("Left of Dock").tag(DockWidget.Side.left)
                                Text("Right of Dock").tag(DockWidget.Side.right)
                            }
                            .labelsHidden()
                            .frame(width: 140)
                            .accessibilityIdentifier("dockbar-side-" + widget.id)
                            Toggle("Show", isOn: enabledBinding(widget))
                                .labelsHidden()
                                .accessibilityLabel("Show \(widget.title)")
                                .accessibilityIdentifier("dockbar-widget-" + widget.id)
                            if widget.id.hasPrefix("folder:") {
                                Picker("Open as", selection: folderViewBinding(URL(fileURLWithPath: String(widget.id.dropFirst(7))))) {
                                    ForEach(FolderView.allCases) { Text($0.title).tag($0) }
                                }
                                .labelsHidden()
                                .frame(width: 110)
                                .accessibilityLabel("Open \(widget.title) as")
                                .accessibilityIdentifier("dockbar-folder-view-" + widget.title)
                                Button {
                                    controller.removeFolder(URL(fileURLWithPath: String(widget.id.dropFirst(7))))
                                    revision += 1
                                } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove folder")
                            }
                        }
                    }
                    if side == .right {
                        Button("Add Folder…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.prompt = "Add"
                            if panel.runModal() == .OK, let url = panel.url {
                                controller.addFolder(url)
                                revision += 1
                            }
                        }
                        .accessibilityIdentifier("dockbar-add-folder")
                    }
                } header: {
                    Text(side == .left ? "Widgets Left of the Dock" : "Widgets Right of the Dock")
                } footer: {
                    Text(side == .left
                         ? "Listed from the screen edge toward the Dock. Use the arrows to change the order."
                         : "Listed from the Dock outward. Click a widget in the bar to open it above the Dock; its tile widens while open. Folders show their newest items.")
                }
            }
        }
        .formStyle(.settingsPage)
    }

    @ViewBuilder
    private func packageRow(_ package: ExternalDockWidgetHost.Package) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(package.manifest.name).font(.headline)
                    Text([package.manifest.version.map { "v\($0)" }, package.manifest.author].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    if let capabilities = package.manifest.capabilities, !capabilities.isEmpty {
                        Text("Can use: " + capabilities.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                switch package.status {
                case .loaded:
                    Label("Loaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityIdentifier("dockbar-package-status-" + package.id)
                case .needsApproval:
                    Button("Approve and Load") { host.approve(package.id); revision += 1 }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("dockbar-package-approve-" + package.id)
                case .failed(let message):
                    Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.caption)
                        .accessibilityIdentifier("dockbar-package-status-" + package.id)
                }
                Button("Remove", role: .destructive) { host.remove(package.id); revision += 1 }
                    .accessibilityIdentifier("dockbar-package-remove-" + package.id)
            }
            ForEach(package.widgetIDs, id: \.self) { key in
                ForEach(host.settingDescriptors(for: key), id: \.key) { setting in
                    WidgetSettingRow(host: host, widgetKey: key, setting: setting)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func enabledBinding(_ widget: DockWidget) -> Binding<Bool> {
        Binding(get: { controller.isWidgetEnabled(widget.id) },
                set: { controller.setWidget(widget.id, enabled: $0); revision += 1 })
    }

    private func folderViewBinding(_ url: URL) -> Binding<FolderView> {
        Binding(get: { controller.options(for: url).view },
                set: { view in
                    var options = controller.options(for: url)
                    options.view = view
                    controller.setOptions(options, for: url)
                    revision += 1
                })
    }

    private func sideBinding(_ widget: DockWidget) -> Binding<DockWidget.Side> {
        Binding(get: { controller.side(for: widget) },
                set: { controller.setSide($0, for: widget); revision += 1 })
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch controller.status {
        case .off:
            Text("Off").foregroundStyle(.secondary).accessibilityIdentifier("dockbar-status")
        case .needsAccessibility:
            Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .accessibilityIdentifier("dockbar-status")
        case .unsupportedOrientation(let side):
            Label("The Dock is on the \(side); the bar needs it at the bottom", systemImage: "info.circle.fill").foregroundStyle(.orange)
                .accessibilityIdentifier("dockbar-status")
        case .dockUnavailable:
            Label("Can't find the Dock", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                .accessibilityIdentifier("dockbar-status")
        case .active:
            Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityIdentifier("dockbar-status")
        case .hiddenWithDock:
            Label("Hidden while the Dock is hidden", systemImage: "eye.slash").foregroundStyle(.secondary)
                .accessibilityIdentifier("dockbar-status")
        }
    }
}

extension SettingsPane {
    @MainActor static let dockBar = SettingsPane(
        id: "dock-bar", title: "Dock Bar", symbol: "dock.rectangle", tint: .mint,
        group: "Dock", subtitle: "A bar of live widgets that sits beside the macOS Dock.",
        content: { AnyView(DockBarSettings()) }
    )
}

/// One setting a Dock widget declared, drawn as the matching control.
private struct WidgetSettingRow: View {
    let host: ExternalDockWidgetHost
    let widgetKey: String
    let setting: VehlaDockWidgetSettingDescriptor
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch setting.kind {
            case .toggle:
                Toggle(setting.title, isOn: Binding(
                    get: { value() == "true" },
                    set: { host.setSetting($0 ? "true" : "false", for: setting.key, widgetKey: widgetKey) }
                ))
            case .choice:
                Picker(setting.title, selection: Binding(get: { value() }, set: { host.setSetting($0, for: setting.key, widgetKey: widgetKey) })) {
                    ForEach(Array(setting.choiceIDs.enumerated()), id: \.offset) { index, id in
                        Text(setting.choiceTitles[index]).tag(id)
                    }
                }
            case .text:
                TextField(setting.title, text: $text)
                    .onAppear { text = value() }
                    .onSubmit { host.setSetting(text, for: setting.key, widgetKey: widgetKey) }
            case .number:
                HStack {
                    Text(setting.title)
                    Slider(value: Binding(get: { Double(value()) ?? setting.minimum },
                                          set: { host.setSetting(String($0), for: setting.key, widgetKey: widgetKey) }),
                           in: setting.minimum...setting.maximum)
                }
            }
            if let detail = setting.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.leading, 12)
        .accessibilityIdentifier("dockbar-setting-\(widgetKey)-\(setting.key)")
    }

    private func value() -> String { host.settingValue(setting.key, widgetKey: widgetKey, default: setting.defaultValue) }
}
