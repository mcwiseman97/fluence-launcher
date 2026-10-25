import AppKit
import SwiftUI

struct BarberSettings: View {
    @State private var barber = BarberService.shared
    @State private var dragTarget: BarberZone?
    @State private var confirmReset = false

    private static let intervals: [(Double, String)] = [(1, "Every second"), (2, "Every 2 seconds"), (5, "Every 5 seconds"), (10, "Every 10 seconds")]
    private static let hoverChoices: [(Double, String)] = [(0, "Off"), (0.3, "Quick"), (0.6, "Short rest"), (1.0, "Long rest")]

    var body: some View {
        Form {
            barberSection
            appsSection
            chevronSection
            spacingSection
        }
        .formStyle(.settingsPage)
        .confirmationDialog("Reset Barber?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset and Show Everything", role: .destructive) { barber.resetBarber() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Barber forgets where its chevron and dividers were and which icons you hid. Every icon shows again. Your other settings stay.")
        }
        .onAppear { barber.holdOpen() }
        .onDisappear { barber.releaseHold() }
    }

    // MARK: Barber

    private var barberSection: some View {
        Section {
            Toggle(isOn: $barber.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide menu bar icons").font(.body.weight(.medium))
                    Text("Adds a chevron to the menu bar. Icons to the left of it are taken out of the bar until you click it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("barber-enable")

            LabeledContent {
                if barber.accessibilityTrusted {
                    Label("Enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Enable") { barber.requestAccessibility() }.accessibilityIdentifier("barber-accessibility")
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Accessibility")
                    Text("Lets Barber read where macOS places each menu bar icon, so it knows which sit left of the chevron. Hiding works without it, but the lists below stay empty.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Toggle("Hide icons again automatically", isOn: $barber.autoHide)
                .disabled(!barber.enabled)
                .accessibilityIdentifier("barber-autohide")
            LabeledContent("Hide after") {
                HStack {
                    Slider(value: $barber.hideAfter, in: 5...60, step: 5).frame(width: 180)
                    Text("\(Int(barber.hideAfter)) s").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
            }
            .disabled(!barber.enabled || !barber.autoHide)

            Toggle(isOn: $barber.showOnLargeDisplays) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show all icons on large displays")
                    Text("Barber pauses on a wide display, such as an ultrawide monitor: every icon stays in the menu bar and the chevron steps aside. Move back to a smaller display, like the MacBook's own screen, and it hides your icons again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .disabled(!barber.enabled)
            .accessibilityIdentifier("barber-large")
            if barber.isPausedForLargeDisplay {
                Label("Paused on this display. Every icon is showing.", systemImage: "pause.circle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            LabeledContent("Display size") {
                HStack {
                    Slider(value: $barber.largeDisplayWidth, in: 1000...3600, step: 100).frame(width: 180)
                    Text("\(Int(barber.largeDisplayWidth)) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                }
            }
            .disabled(!barber.enabled || !barber.showOnLargeDisplays)
            Text("The smallest display width, in points, that pauses Barber. Your displays: \(barber.displaysDescription()).")
                .font(.callout).foregroundStyle(.secondary)

            Picker("Check the menu bar", selection: $barber.checkInterval) {
                ForEach(Self.intervals, id: \.0) { Text($0.1).tag($0.0) }
            }
            .disabled(!barber.enabled)
            Text("Checking less often saves a little battery.").font(.callout).foregroundStyle(.secondary)

            LabeledContent {
                HStack {
                    Button("Show All Icons Now") { barber.showAllNow() }
                        .disabled(!barber.enabled)
                        .accessibilityIdentifier("barber-show-all")
                    Button("Reset Barber…") { confirmReset = true }
                        .accessibilityIdentifier("barber-reset")
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trouble finding an icon?")
                    Text("Show All Icons Now brings every hidden icon back until you next click the chevron. Reset Barber starts it over, with no remembered places, and shows everything.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Barber")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("Hold ⌘ and drag an icon to the left of the chevron to hide it. Icons you always want to see, Fluence included, stay to its right.")
                Text("Click the chevron to show the hidden icons, and again to hide them.")
                Text("Hiding works per app: an app with icons on both sides of the chevron stays visible. System icons hide too when you drag them left.")
                Text("Turning Barber off, or quitting Fluence, puts every hidden icon back.")
            }
        }
    }

    // MARK: Menu bar apps

    private var appsSection: some View {
        Section {
            if !barber.enabled {
                Text("Turn on Hide menu bar icons to arrange your menu bar apps.").foregroundStyle(.secondary)
            } else if !barber.accessibilityTrusted {
                Text("Turn on Accessibility above to list your menu bar apps.").foregroundStyle(.secondary)
            } else {
                zone(.shown, title: "Shown", detail: "Always in the menu bar")
                zone(.byPosition, title: "By position", detail: "Hidden when left of the chevron")
                zone(.alwaysHidden, title: "Always hidden", detail: "Open from the chevron's right-click menu, or “hidden icons” in the Command Palette")
                Toggle("Let Barber move icons for me", isOn: $barber.movesIcons)
                Text("Moving an icon replays a Command-drag in the menu bar for about half a second, with the pointer hidden and put back afterwards. Turn this off to move icons yourself.")
                    .font(.callout).foregroundStyle(.secondary)
                if let notice = barber.notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                }
                if barber.inventoryDate != nil, barber.inventory.isEmpty {
                    Text("No menu bar apps found.").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Menu bar apps")
        } footer: {
            Text("Drag an app's icon between the three boxes, or right-click it. Barber reveals the bar for a moment to move an icon. While this page is open the hidden icons stay showing, so they can be listed.")
        }
    }

    private func zone(_ zone: BarberZone, title: String, detail: String) -> some View {
        let items = barber.items(in: zone)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(dragTarget == zone ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(dragTarget == zone ? Color.accentColor : Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: items.isEmpty ? [4] : [])))
                if items.isEmpty {
                    Text("Drag an icon here").font(.callout).foregroundStyle(.tertiary).padding(.horizontal, 12)
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(items) { item in tile(item, in: zone) }
                    }
                    .padding(8)
                }
            }
            .frame(minHeight: 48)
            .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first, let item = barber.inventory.first(where: { $0.id == id }) else { return false }
                Task { await barber.move(item, to: zone) }
                return true
            } isTargeted: { dragTarget = $0 ? zone : (dragTarget == zone ? nil : dragTarget) }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func tile(_ item: BarberItem, in current: BarberZone) -> some View {
        return tileIcon(item)
            .frame(width: 28, height: 28)
            .padding(4)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .help(item.name)
            .accessibilityLabel(item.name)
            .draggable(item.id)
            .contextMenu {
                ForEach(BarberZone.allCases.filter { $0 != current }) { target in
                    Button("Move to \(Self.title(target))") { Task { await barber.move(item, to: target) } }
                }
            }
    }

    @ViewBuilder private func tileIcon(_ item: BarberItem) -> some View {
        if item.isSystem {
            Image(systemName: Self.systemSymbol(item.id)).font(.system(size: 18, weight: .medium)).foregroundStyle(.primary)
        } else {
            Image(nsImage: NSRunningApplication(processIdentifier: item.pid)?.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()).resizable()
        }
    }

    /// Apple's own menu bar icons have no app icon, so each gets a symbol.
    private static func systemSymbol(_ id: String) -> String {
        let key = id.lowercased()
        let table: [(String, String)] = [
            ("battery", "battery.100"), ("controlcenter", "switch.2"), ("clock", "clock"), ("wifi", "wifi"), ("bluetooth", "dot.radiowaves.left.and.right"),
            ("sound", "speaker.wave.2.fill"), ("volume", "speaker.wave.2.fill"), ("focus", "moon.fill"), ("display", "display"), ("airplay", "airplayvideo"),
            ("spotlight", "magnifyingglass"), ("siri", "waveform"), ("keyboard", "keyboard"), ("textinput", "keyboard"), ("vpn", "lock.shield"), ("timemachine", "clock.arrow.circlepath"),
        ]
        return table.first { key.contains($0.0) }?.1 ?? "square.grid.2x2"
    }

    private static func title(_ zone: BarberZone) -> String {
        switch zone { case .shown: "Shown"; case .byPosition: "By position"; case .alwaysHidden: "Always hidden" }
    }

    // MARK: Chevron and shortcuts

    private var chevronSection: some View {
        Section {
            LabeledContent("Show or hide icons") { ShortcutRecorder(id: ShortcutStore.toolKey(LauncherTool.barber.id)) }
            Text("Also available in the Command Palette: type “barber”.").font(.callout).foregroundStyle(.secondary)

            Picker("Reveal on hover", selection: $barber.hoverDelay) {
                ForEach(Self.hoverChoices, id: \.0) { Text($0.1).tag($0.0) }
            }
            .disabled(!barber.enabled)
            Text("Rest the pointer on the menu bar to show the icons. They hide again when it leaves the bar, unless a menu is open.")
                .font(.callout).foregroundStyle(.secondary)

            LabeledContent("Chevron style") {
                HStack(spacing: 6) {
                    ForEach(BarberService.ChevronStyle.allCases) { style in
                        Button { barber.chevronStyle = style } label: {
                            Image(systemName: style.previewSymbol)
                                .frame(width: 34, height: 26)
                                .background(barber.chevronStyle == style ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(style.title)
                        .accessibilityLabel(style.title)
                        .accessibilityAddTraits(barber.chevronStyle == style ? .isSelected : [])
                    }
                }
            }
            Toggle("Hide the chevron when nothing is hidden", isOn: $barber.hideChevronWhenEmpty)
                .disabled(!barber.enabled)
            Text("Hold ⌘ to show it again, so you can still drag icons to its left.").font(.callout).foregroundStyle(.secondary)
        } header: {
            Text("Chevron and shortcuts")
        }
    }

    // MARK: Spacing

    private var spacingSection: some View {
        Section {
            LabeledContent("Space between menu bar icons") {
                HStack {
                    Slider(value: $barber.spacing, in: BarberService.spacingRange, step: 1).frame(width: 200)
                    Text(barber.spacing >= BarberService.defaultSpacing ? "Default" : "\(Int(barber.spacing)) pt")
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                }
            }
            HStack {
                Button("Reset to Default") { barber.resetSpacing() }
                Spacer()
                if barber.isApplyingSpacing { ProgressView().controlSize(.small) }
                Button("Apply Now") { Task { await barber.applySpacing(confirming: true) } }.disabled(barber.isApplyingSpacing)
                    .accessibilityIdentifier("barber-apply-spacing")
            }
            if let note = barber.spacingNote { Text(note).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Icon spacing")
        } footer: {
            Text("macOS applies icon spacing when an app opens. Apply Now restarts the system icons and menu bar apps that have no Dock icon. On macOS 27 Apple's own icons only partly follow this setting.")
        }
    }
}

/// Wraps its children onto new lines, like text.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 600, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        var origins: [CGPoint] = []
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowHeight), origins)
    }
}

extension SettingsPane {
    @MainActor static let barber = SettingsPane(
        id: "barber", title: "Barber", symbol: "scissors", tint: .indigo,
        subtitle: "Hide menu bar icons until you want them.",
        content: { AnyView(BarberSettings()) }
    )
}
