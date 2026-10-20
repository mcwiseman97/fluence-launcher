import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings page

/// Caffeine's page in Settings: the switch, the default duration, automation and the rest of its options.
struct CaffeineOptions: View {
    @State private var caffeine = CaffeineService.shared
    @AppStorage(StatusItemController.leftClickTogglesKey) private var leftClick = true

    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "moon.zzz.fill").font(.system(size: 18)).foregroundStyle(.secondary).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep awake").font(.body.weight(.medium))
                    Text(statusLine).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("caffeine-status")
                }
                Spacer()
                Toggle("Keep awake", isOn: Binding(get: { caffeine.isActive }, set: { $0 ? caffeine.start(for: caffeine.defaultDuration) : caffeine.stop() }))
                    .labelsHidden().toggleStyle(.switch)
                    .accessibilityIdentifier("caffeine-switch")
            }
            .padding(.vertical, 2)
        }

        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                ForEach(CaffeineService.durations, id: \.label) { item in
                    let selected = (caffeine.defaultSeconds == (item.seconds ?? 0))
                    Button { caffeine.defaultSeconds = item.seconds ?? 0 } label: {
                        Text(item.label).frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
                            .foregroundStyle(selected ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("caffeine-default-" + item.short)
                }
            }
            .padding(.vertical, 4)
        } header: { Text("Default duration") } footer: {
            Text("How long the switch above, and a click on the menu bar icon, keep the Mac awake.")
        }

        Section {
            HStack(spacing: 10) {
                automationCard("External display", symbol: "display", isOn: $caffeine.autoExternalDisplay, id: "caffeine-auto-display")
                automationCard("Power", symbol: "powerplug.fill", isOn: $caffeine.autoPower, id: "caffeine-auto-power")
                automationCard("Applications", symbol: "app.fill", isOn: Binding(
                    get: { !caffeine.autoApps.isEmpty }, set: { if !$0 { caffeine.autoApps = [] } }), id: "caffeine-auto-apps")
            }
            ForEach(caffeine.autoApps, id: \.self) { id in
                HStack {
                    Text(appName(id))
                    Spacer()
                    Button { caffeine.autoApps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(appName(id))")
                }
            }
            Button("Add Application…") { addApplication() }
                .accessibilityIdentifier("caffeine-add-app")
        } header: { Text("Automation") } footer: {
            Text("Starts when any selected condition is active, and ends when none is. A session you start by hand is never ended by this.")
        }

        Section {
            Toggle(isOn: $caffeine.pauseWhenLocked) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pause while the Mac is locked")
                    Text("Follows normal sleep rules while locked and resumes the remaining session after you unlock.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("caffeine-pause-locked")
        }

        Section {
            Toggle("Allow the display to sleep", isOn: Binding(get: { !caffeine.keepDisplayAwake }, set: { caffeine.keepDisplayAwake = !$0 }))
                .accessibilityIdentifier("caffeine-display")
            Toggle("Keep awake when Fluence Launcher opens", isOn: $caffeine.startOnLaunch)
                .accessibilityIdentifier("caffeine-start-on-launch")
            Toggle("Move the pointer slightly", isOn: $caffeine.movePointer)
                .accessibilityIdentifier("caffeine-move-pointer")
            Toggle("Right-click the menu bar icon to toggle keeping awake", isOn: $leftClick)
                .accessibilityIdentifier("caffeine-left-click")
            Toggle(isOn: $caffeine.lidClosed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep going with the lid closed")
                    Text("Asks for the administrator password when a session starts, and puts normal sleep back when it ends.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("caffeine-lid")
            if let message = caffeine.lidMessage {
                Text(message).font(.callout).foregroundStyle(.orange)
            }
        } header: { Text("Options") }

        Section {
            IconPicker()
        } header: { Text("Menu bar icon while active") }
    }

    private var statusLine: String {
        guard caffeine.isActive else { return "The Mac follows its normal energy rules" }
        if caffeine.pausedForLock { return "Paused while the Mac is locked" }
        let when = caffeine.until.map { "until " + $0.formatted(date: .omitted, time: .shortened) } ?? "until you turn it off"
        return (caffeine.startedAutomatically ? "Awake automatically, " : "Awake ") + when
    }

    private func automationCard(_ title: String, symbol: String, isOn: Binding<Bool>, id: String) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(isOn.wrappedValue ? Color.accentColor : .secondary)
                Text(title).font(.body.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(12)
            .background(isOn.wrappedValue ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isOn.wrappedValue ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isOn.wrappedValue ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func appName(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !caffeine.autoApps.contains(id) { caffeine.autoApps.append(id) }
        }
    }
}

/// The active icon and its color.
struct IconPicker: View {
    @State private var caffeine = CaffeineService.shared
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack {
                Text("Active icon").font(compact ? .subheadline.weight(.medium) : .body)
                Spacer()
                Text(CaffeineService.icons.first { $0.id == caffeine.iconID }?.title ?? "").foregroundStyle(.secondary).font(.callout)
            }
            HStack(spacing: 8) {
                ForEach(CaffeineService.icons, id: \.id) { icon in
                    let selected = caffeine.iconID == icon.id
                    Button { caffeine.iconID = icon.id } label: {
                        Image(systemName: icon.symbol)
                            .font(.system(size: 16))
                            .foregroundStyle(caffeine.iconColor.nsColor.map { Color(nsColor: $0) } ?? .primary)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(icon.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("caffeine-icon-" + icon.id)
                }
            }
            HStack {
                Text("Active icon color").font(compact ? .subheadline.weight(.medium) : .body)
                Spacer()
                Text(caffeine.iconColor == .none ? "None" : caffeine.iconColor.rawValue.capitalized).foregroundStyle(.secondary).font(.callout)
            }
            HStack(spacing: 8) {
                ForEach(CaffeineService.IconColor.allCases) { color in
                    let selected = caffeine.iconColor == color
                    Button { caffeine.iconColor = color } label: {
                        ZStack {
                            if let ns = color.nsColor {
                                Circle().fill(Color(nsColor: ns)).frame(width: 20, height: 20)
                            } else {
                                Image(systemName: "nosign").font(.system(size: 18)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color == .none ? "No color" : color.rawValue.capitalized)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("caffeine-color-" + color.rawValue)
                }
            }
        }
    }
}

// MARK: - Menu bar panel section

/// The Keep Awake card at the top of the menu bar panel: a switch, duration chips, and an Options group that can
/// be folded away.
struct CaffeineMenuSection: View {
    @State private var caffeine = CaffeineService.shared
    @AppStorage(StatusItemController.leftClickTogglesKey) private var leftClick = true
    /// Folded away every time the panel opens.
    @State private var optionsOpen = false
    @State private var choosingTime = false
    @State private var untilTime = Date().addingTimeInterval(3600)
    @Environment(\.openSettingsPane) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("KEEP AWAKE").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text(statusLine).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 6)
                    durationMenu
                    Toggle("Keep awake", isOn: Binding(get: { caffeine.isActive }, set: { $0 ? caffeine.start(for: caffeine.defaultDuration) : caffeine.stop() }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .accessibilityIdentifier("menubar-toggle-caffeine")
                }
                .popover(isPresented: $choosingTime, arrowEdge: .bottom) { untilPicker }

                DisclosureGroup(isExpanded: $optionsOpen) {
                    VStack(alignment: .leading, spacing: 10) {
                        IconPicker(compact: true)
                        Divider().opacity(0.2)
                        optionRow("display", "Allow the display to sleep", Binding(get: { !caffeine.keepDisplayAwake }, set: { caffeine.keepDisplayAwake = !$0 }), id: "menubar-caffeine-display")
                        optionRow("play.circle", "Keep awake when Fluence opens", $caffeine.startOnLaunch, id: "menubar-caffeine-launch")
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.fill").frame(width: 20).foregroundStyle(.secondary)
                            Text("Automation").font(.system(size: 13))
                            Spacer()
                            Button { openSettings("tool-caffeine") } label: {
                                HStack(spacing: 4) {
                                    Text(caffeine.automationEnabled ? "On" : "Off").foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("menubar-caffeine-automation")
                        }
                        optionRow("cursorarrow.motionlines", "Move pointer slightly", $caffeine.movePointer, id: "menubar-caffeine-pointer")
                        optionRow("cursorarrow.click", "Right-click the menu bar icon to toggle", $leftClick, id: "menubar-caffeine-leftclick")
                        Divider().opacity(0.2)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Keep going with the lid closed").font(.system(size: 13, weight: .medium))
                                Spacer()
                                Toggle("Keep going with the lid closed", isOn: $caffeine.lidClosed)
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .accessibilityIdentifier("menubar-caffeine-lid")
                            }
                            Text(caffeine.lidMessage ?? "Will ask for the administrator password.")
                                .font(.system(size: 11)).foregroundStyle(caffeine.lidMessage == nil ? Color.secondary : Color.orange)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Options").font(.system(size: 13, weight: .medium))
                }
                .accessibilityIdentifier("menubar-caffeine-options")
            }
            .padding(12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    /// How long a session lasts: the length shown is the running session's, or what the switch will start with.
    private var durationLabel: String {
        if caffeine.isActive {
            if let match = CaffeineService.durations.first(where: { $0.seconds == caffeine.sessionSeconds }) { return match.short }
            return caffeine.sessionSeconds == nil ? "∞" : "Until…"
        }
        return CaffeineService.durations.first { $0.seconds == caffeine.defaultDuration }?.short ?? "Duration"
    }

    private var durationMenu: some View {
        Menu {
            ForEach(CaffeineService.durations, id: \.short) { item in
                let selected = caffeine.isActive && caffeine.sessionSeconds == item.seconds
                Button { caffeine.chip(item.seconds) } label: {
                    if selected { Label(item.label, systemImage: "checkmark") } else { Text(item.label) }
                }
                .accessibilityIdentifier("menubar-caffeine-" + item.short)
            }
            Divider()
            Button { choosingTime = true } label: { Label("Until a time…", systemImage: "clock") }
                .accessibilityIdentifier("menubar-caffeine-until")
        } label: {
            HStack(spacing: 4) {
                Text(durationLabel).font(.system(size: 12, weight: .medium)).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.white.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("How long to keep the Mac awake")
        .accessibilityLabel("Keep awake duration")
        .accessibilityValue(durationLabel)
        .accessibilityIdentifier("menubar-caffeine-duration")
    }

    private var statusLine: String {
        guard caffeine.isActive else { return "Sleeps as usual" }
        if caffeine.pausedForLock { return "Paused while locked" }
        return caffeine.until.map { "Awake until " + $0.formatted(date: .omitted, time: .shortened) } ?? "Awake until you stop it"
    }

    private func optionRow(_ symbol: String, _ title: String, _ binding: Binding<Bool>, id: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier(id)
        }
    }

    private var untilPicker: some View {
        VStack(spacing: 12) {
            Text("Keep awake until").font(.headline)
            DatePicker("Time", selection: $untilTime, displayedComponents: .hourAndMinute)
                .labelsHidden().datePickerStyle(.stepperField)
            Button("Start") {
                caffeine.start(until: untilTime)
                choosingTime = false
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }
}

// MARK: - Opening a Settings page from the panel

private struct OpenSettingsPaneKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var openSettingsPane: @MainActor @Sendable (String) -> Void {
        get { self[OpenSettingsPaneKey.self] }
        set { self[OpenSettingsPaneKey.self] = newValue }
    }
}


/// A visible row for turning the keyboard off while it is cleaned.
struct KeyboardCleaningCard: View {
    @State private var keyboard = KeyboardCleaning.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("KEYBOARD CLEANING").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Image(systemName: "keyboard").font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(keyboard.isOn ? "Keyboard is off" : "Turn the keyboard off").font(.system(size: 13, weight: .medium))
                        Text(keyboard.message ?? "So you can wipe it without typing. A Done button stays on screen.")
                            .font(.system(size: 11)).foregroundStyle(keyboard.message == nil ? Color.secondary : Color.orange)
                    }
                    Spacer(minLength: 8)
                    Toggle("Keyboard cleaning", isOn: Binding(get: { keyboard.isOn }, set: { _ in keyboard.toggle() }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .accessibilityIdentifier("menubar-keyboard-cleaning")
                }
            }
            .padding(12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}
