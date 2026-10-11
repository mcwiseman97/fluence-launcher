import AppKit
import SwiftUI

/// Settings → Dock Bar: turn the widget bar on, and choose which widgets show on which side of the Dock.
struct DockBarSettings: View {
    @State private var controller = DockBarController.shared
    @State private var monitor = DockMonitor.shared
    @AppStorage(DockBarController.enabledKey) private var enabled = false
    @State private var revision = 0

    var body: some View {
        let _ = revision
        Form {
            Section {
                Toggle("Show the Dock bar", isOn: $enabled)
                    .accessibilityIdentifier("dockbar-enabled")
                    .onChange(of: enabled) { controller.apply() }
                if enabled {
                    LabeledContent("Status") { statusLabel }
                    if controller.status == .needsAccessibility {
                        Button("Open Accessibility Settings") { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
                            .accessibilityIdentifier("dockbar-open-settings")
                    }
                }
            } header: {
                Text("Dock Bar")
            } footer: {
                Text("Adds widgets beside the macOS Dock at the same height. The bar follows the Dock: it moves when apps are added or removed, and hides while the Dock is hidden. It needs the Accessibility permission to see where the Dock is, and works with the Dock at the bottom of the screen.")
            }

            Section {
                ForEach(controller.allWidgets()) { widget in
                    HStack {
                        Label(widget.title, systemImage: widget.symbol)
                        Spacer()
                        Picker("Side", selection: sideBinding(widget)) {
                            Text("Left of Dock").tag(DockWidget.Side.left)
                            Text("Right of Dock").tag(DockWidget.Side.right)
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        .accessibilityIdentifier("dockbar-side-" + widget.id)
                        if widget.inline != nil {
                            Toggle("Wide", isOn: wideBinding(widget))
                                .toggleStyle(.checkbox)
                                .accessibilityIdentifier("dockbar-wide-" + widget.id)
                        }
                        Toggle("Show", isOn: enabledBinding(widget))
                            .labelsHidden()
                            .accessibilityLabel("Show \(widget.title)")
                            .accessibilityIdentifier("dockbar-widget-" + widget.id)
                        if widget.id.hasPrefix("folder:") {
                            Button {
                                controller.removeFolder(URL(fileURLWithPath: String(widget.id.dropFirst(7))))
                                revision += 1
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove folder")
                        }
                    }
                }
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
            } header: {
                Text("Widgets")
            } footer: {
                Text("Click a widget in the bar to open it above the Dock. Folders show their newest items.")
            }
        }
        .formStyle(.grouped)
    }

    private func enabledBinding(_ widget: DockWidget) -> Binding<Bool> {
        Binding(get: { controller.isWidgetEnabled(widget.id) },
                set: { controller.setWidget(widget.id, enabled: $0); revision += 1 })
    }

    private func wideBinding(_ widget: DockWidget) -> Binding<Bool> {
        Binding(get: { controller.isWide(widget) },
                set: { controller.setWide($0, for: widget); revision += 1 })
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
        id: "dock-bar", title: "Dock Bar", symbol: "dock.rectangle", tint: .indigo,
        content: { AnyView(DockBarSettings()) }
    )
}
