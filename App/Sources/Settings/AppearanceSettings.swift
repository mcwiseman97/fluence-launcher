import SwiftUI

struct AppearanceSettings: View {
    @AppStorage("showHints") private var showHints = true
    @AppStorage(FluenceTheme.storageKey) private var themeChoice = ThemeID.current.rawValue
    @AppStorage(ThemeAppearance.key) private var schemeChoice = ThemeAppearance.Choice.light.rawValue
    private var appearance = AppearanceStorage()

    var body: some View {
        Form {
            Section {
                ThemePicker()
            } header: {
                Text("Theme")
            } footer: {
                Text(ThemeID(rawValue: themeChoice)?.summary ?? "")
            }

            if themeChoice == ThemeID.paper.rawValue {
                Section {
                    Picker("Color scheme", selection: $schemeChoice) {
                        ForEach(ThemeAppearance.Choice.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("setting-theme-scheme")
                    .onChange(of: schemeChoice) { _, _ in ThemeAppearance.apply() }
                } header: {
                    Text("Paper")
                } footer: {
                    Text("Paper is light by default. Choose Dark for warm charcoal, or follow your Mac.")
                }
            } else if themeChoice == ThemeID.current.rawValue {
            Section {
                LauncherPreview(style: appearance.style, height: 190)
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Preview of the launcher")
                    .accessibilityValue(appearance.mode.title)
                    .accessibilityIdentifier("appearance-preview")
            } header: {
                Text("Preview")
            } footer: {
                Text("This is how the launcher will look. Changes apply right away, including to the launcher itself.")
            }

            Section {
                HStack(spacing: 12) {
                    ForEach(AppearanceMode.allCases) { mode in
                        ModeCard(mode: mode, isSelected: appearance.mode == mode,
                                 style: PanelGlass.resolve(mode: mode, blend: appearance.blend, tint: appearance.tint)) {
                            appearance.mode = mode
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Style")
            }

            if appearance.mode == .custom {
                Section {
                    LabeledContent("Glass") {
                        HStack {
                            Text("Frosted").font(.caption).foregroundStyle(.secondary)
                            Slider(value: appearance.$blend, in: 0...1)
                                .frame(width: 220)
                                .accessibilityLabel("Frosted to liquid")
                                .accessibilityIdentifier("appearance-blend")
                            Text("Liquid").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Tint") {
                        HStack {
                            Text("None").font(.caption).foregroundStyle(.secondary)
                            Slider(value: appearance.$tint, in: 0...1)
                                .frame(width: 220)
                                .accessibilityLabel("Tint amount")
                                .accessibilityIdentifier("appearance-tint")
                            Text("Accent").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Custom")
                } footer: {
                    Text("Drag toward Liquid for a lighter, more see-through panel, or toward Frosted for more blur.")
                }
            }

            }

            Section {
                MenuBarIconPicker()
            } header: {
                Text("Menu Bar Icon")
            } footer: {
                Text("Pick the symbol shown in the menu bar. It changes right away. A cup replaces it while Caffeine is on.")
            }

            Section {
                Toggle("Show keyboard hints", isOn: $showHints)
                    .accessibilityIdentifier("setting-hints")
            } header: {
                Text("Interface")
            } footer: {
                Text("The shortcut reminders along the bottom of the launcher.")
            }
        }
        .formStyle(.settingsPage)
    }
}

/// A selectable card showing one style on a miniature launcher.
private struct ModeCard: View {
    let mode: AppearanceMode
    let isSelected: Bool
    let style: PanelGlass
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                LauncherPreview(style: style, height: 96, compact: true)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(mode.title).font(.headline)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityHint(mode.summary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("mode-" + mode.rawValue)
    }
}

/// A miniature of the launcher over a sample wallpaper, drawn with the same glass the real panel uses.
struct LauncherPreview: View {
    let style: PanelGlass
    var height: CGFloat = 250
    var compact = false

    var body: some View {
        // The size comes from the frame alone; the wallpaper and panel are drawn
        // inside it, so their contents can never widen the Settings window.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background { wallpaper.clipped() }
            .overlay { panel }
            .clipped()
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 14 : 22, style: .continuous)
        return GlassEffectContainer(spacing: 8) {
            VStack(spacing: compact ? 4 : 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(compact ? .system(size: 8) : .callout)
                    Text("Search apps and commands").font(compact ? .system(size: 8) : .callout).lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, compact ? 8 : 14)
                .frame(height: compact ? 18 : 34)
                .glassEffect(.regular, in: .capsule)

                ForEach(Array([("safari", "Safari"), ("note.text", "Quick Notes"), ("calendar", "Calendar")].enumerated()), id: \.offset) { index, row in
                    HStack(spacing: compact ? 5 : 10) {
                        Image(systemName: row.0).font(compact ? .system(size: 8) : .body).frame(width: compact ? 10 : 22)
                        Text(row.1).font(compact ? .system(size: 8, weight: .medium) : .callout.weight(.medium))
                        Spacer()
                    }
                    .padding(.horizontal, compact ? 6 : 12)
                    .frame(height: compact ? 15 : 30)
                    .background { if index == 0 { SelectionHighlight(cornerRadius: compact ? 6 : 12) } }
                }
            }
            .padding(compact ? 8 : 14)
            .frame(width: compact ? 140 : 340)
            .glassSurface(style, in: shape)
        }
    }

    /// A busy sample wallpaper, so the difference between frosted and see-through glass is obvious.
    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [.indigo, .purple, .pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.yellow).frame(width: compact ? 36 : 90).offset(x: compact ? -50 : -110, y: compact ? -16 : -40)
            Circle().fill(.cyan).frame(width: compact ? 28 : 70).offset(x: compact ? 52 : 130, y: compact ? 20 : 50)
            Rectangle().fill(.white.opacity(0.5)).frame(width: 12, height: 400).rotationEffect(.degrees(25)).offset(x: 40)
            // Wholly behind the sample launcher: clear glass shows it and frosted glass blurs it away. Lower down it
            // straddled the launcher's edge and was cut off by the preview's own.
            Text("Aa  Bb  Cc  Dd").font(.system(size: compact ? 16 : 40, weight: .heavy)).foregroundStyle(.white.opacity(compact ? 0.55 : 1)).offset(y: compact ? 14 : 34)
        }
    }
}

extension SettingsPane {
    @MainActor static let appearance = SettingsPane(
        id: "appearance", title: "Appearance", symbol: "paintbrush", tint: .purple,
        group: "Launcher", subtitle: "How the launcher window looks: theme, glass and layout.",
        content: { AnyView(AppearanceSettings()) }
    )
}

/// Two cards, one per theme, each drawn in its own palette. Picking one rebuilds the launcher and Settings at once.
private struct ThemePicker: View {
    @AppStorage(FluenceTheme.storageKey) private var choice = ThemeID.current.rawValue

    var body: some View {
        HStack(spacing: 12) {
            ForEach(ThemeID.allCases) { id in
                let selected = choice == id.rawValue
                Button {
                    choice = id.rawValue
                    ThemeAppearance.apply()
                } label: {
                    VStack(spacing: 8) {
                        ZStack {
                            if id == .current {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(LinearGradient(colors: [.indigo.opacity(0.55), .teal.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.25)).frame(height: 18).padding(.horizontal, 14).offset(y: -10)
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.35)).frame(height: 14).padding(.horizontal, 14).offset(y: 14)
                            } else if id == .dockGlass {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LinearGradient(colors: [Color(hex: 0x2B3550), Color(hex: 0x1A1F2E)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.14)).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.30), lineWidth: 0.75)).frame(height: 18).padding(.horizontal, 14).offset(y: -10)
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.20)).frame(height: 14).padding(.horizontal, 14).offset(y: 14)
                            } else {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0xF5F0E6))
                                Rectangle().fill(Color(hex: 0x241F19).opacity(0.5)).frame(height: 1).padding(.horizontal, 16).offset(y: -12)
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: 0xEDE6D8)).overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(hex: 0x3A2E1C).opacity(0.18), lineWidth: 0.75)).frame(height: 16).padding(.horizontal, 14).offset(y: 12)
                                Capsule().fill(Color(hex: 0xB9482A)).frame(width: 22, height: 3).offset(x: -22, y: -28)
                            }
                        }
                        .frame(height: 84)
                        Text(id.title).font(.system(size: 13, weight: .medium))
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? FluenceTheme.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(id.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("theme-" + id.rawValue)
            }
        }
        .padding(.vertical, 4)
    }
}
