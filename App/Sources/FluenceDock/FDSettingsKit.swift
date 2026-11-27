import AppKit
import SwiftUI

// MARK: - Row specs (data-driven so search and pages share one source)

struct FDRowSpec: Identifiable {
    let id = UUID()
    var title: String
    var desc: String
    var indent = 0
    var visible: @MainActor (FDSettings) -> Bool = { _ in true }
    var fullWidth = false
    var content: @MainActor (FDStore) -> AnyView
}

struct FDSection: Identifiable {
    let id = UUID()
    var title: String?
    var caption: String?
    var rows: [FDRowSpec]
}

@MainActor
enum FDRow {
    static func toggle(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, Bool>, indent: Int = 0,
                       when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }, onChange: (@MainActor (Bool) -> Void)? = nil) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(Toggle("", isOn: Binding(get: { store.s[keyPath: kp] }, set: { store.s[keyPath: kp] = $0; onChange?($0) }))
                .labelsHidden().toggleStyle(.switch).tint(.accentColor))
        }
    }

    static func popup<T: FDChoice>(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, T>, indent: Int = 0,
                                   options: [T]? = nil, when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(Picker("", selection: Binding(get: { store.s[keyPath: kp] }, set: { store.s[keyPath: kp] = $0 })) {
                ForEach(options ?? Array(T.allCases), id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.menu).fixedSize())
        }
    }

    static func slider(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, Double>, range: ClosedRange<Double>, step: Double,
                       unit: String, decimals: Int = 0, indent: Int = 0, when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }) -> FDRowSpec {
        let reset = FDSettings()[keyPath: kp]
        return FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(HStack(spacing: 12) {
                Slider(value: Binding(get: { store.s[keyPath: kp] }, set: { store.s[keyPath: kp] = $0 }), in: range, step: step)
                    .frame(width: 200)
                Text("\(String(format: "%.\(decimals)f", store.s[keyPath: kp]))\(unit)")
                    .font(.system(size: 13, weight: .medium)).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                Button("Reset") { store.s[keyPath: kp] = reset }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    .disabled(store.s[keyPath: kp] == reset)
            })
        }
    }

    static func slider(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, Int>, intRange: ClosedRange<Int>, indent: Int = 0,
                       when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }) -> FDRowSpec {
        let reset = FDSettings()[keyPath: kp]
        return FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(HStack(spacing: 12) {
                Slider(value: Binding(get: { Double(store.s[keyPath: kp]) }, set: { store.s[keyPath: kp] = Int($0.rounded()) }), in: Double(intRange.lowerBound)...Double(intRange.upperBound), step: 1)
                    .frame(width: 200)
                Text("\(store.s[keyPath: kp])").font(.system(size: 13, weight: .medium)).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                Button("Reset") { store.s[keyPath: kp] = reset }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).disabled(store.s[keyPath: kp] == reset)
            })
        }
    }

    static func keyChar(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, String>, indent: Int = 0,
                        when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(TextField("", text: Binding(get: { store.s[keyPath: kp] }, set: { v in if let c = v.last { store.s[keyPath: kp] = String(c).lowercased() } }))
                .multilineTextAlignment(.center).frame(width: 44).textFieldStyle(.roundedBorder))
        }
    }

    static func button(_ title: String, _ desc: String, label: String, indent: Int = 0, role: ButtonRole? = nil,
                       when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }, action: @escaping @MainActor () -> Void) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { _ in
            AnyView(Button(role: role) { action() } label: { Text(label).font(.system(size: 12, weight: .medium)).padding(.horizontal, 6) }
                .buttonStyle(.bordered).controlSize(.regular))
        }
    }

    static func custom(_ title: String, _ desc: String, indent: Int = 0, when: @escaping @MainActor (FDSettings) -> Bool = { _ in true },
                       @ViewBuilder _ content: @escaping @MainActor (FDStore) -> some View) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { AnyView(content($0)) }
    }
}

// MARK: - Look

struct FDCardRow: View {
    let title: String
    let desc: String
    var indent = 0
    let trailing: AnyView

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if !desc.isEmpty {
                    Text(desc).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(FDCardBackground(opacity: indent == 0 ? 0.07 : 0.05))
        .padding(.leading, CGFloat(indent) * 16)
    }
}

struct FDCardBackground: View {
    var opacity = 0.07
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(opacity))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75))
    }
}

struct FDSectionView: View {
    let section: FDSection
    let store: FDStore

    var body: some View {
        let rows = section.rows.filter { $0.visible(store.s) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let t = section.title { Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4) }
                ForEach(rows) { row in
                    if row.fullWidth {
                        row.content(store).padding(14).frame(maxWidth: .infinity, alignment: .topLeading).background(FDCardBackground())
                    } else {
                        FDCardRow(title: row.title, desc: row.desc, indent: row.indent, trailing: row.content(store))
                    }
                }
                if let c = section.caption {
                    Text(c).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 2)
                }
            }
        }
    }
}

struct FDNote: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10)).padding(.top, 2)
            Text(text).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary).padding(.horizontal, 6)
    }
}

// MARK: - Pages

enum FDPageID: String, CaseIterable, Identifiable {
    case setup, apps, appearance, controlCenter, fileTray, placement, trash, stacks, marketplace, installed, windowPreviews, windowSwitcher, glance, sharedStyle, interactions, gestures, shortcuts, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: "Setup"
        case .apps: "Apps & Profiles"
        case .appearance: "Appearance"
        case .controlCenter: "Control Center"
        case .fileTray: "File Tray"
        case .placement: "Placement & Hiding"
        case .trash: "Trash"
        case .stacks: "Stacks"
        case .marketplace: "Marketplace"
        case .installed: "Installed"
        case .windowPreviews: "Window Previews"
        case .windowSwitcher: "Window Switcher"
        case .glance: "Glance"
        case .sharedStyle: "Shared Style"
        case .gestures: "Gestures"
        case .shortcuts: "Shortcuts"
        case .interactions: "Interactions"
        case .about: "About"
        }
    }
    var symbol: String {
        switch self {
        case .setup: "checklist"
        case .apps: "square.grid.2x2"
        case .appearance: "paintbrush.pointed"
        case .controlCenter: "slider.horizontal.3"
        case .fileTray: "tray.and.arrow.down"
        case .placement: "gearshape"
        case .trash: "trash"
        case .stacks: "square.grid.3x3.fill"
        case .marketplace: "storefront"
        case .installed: "shippingbox"
        case .windowPreviews: "macwindow.on.rectangle"
        case .windowSwitcher: "square.grid.2x2"
        case .glance: "command"
        case .sharedStyle: "paintpalette"
        case .gestures: "hand.draw"
        case .shortcuts: "keyboard"
        case .interactions: "hand.tap"
        case .about: "info.circle"
        }
    }
    var group: String {
        switch self {
        case .setup, .apps, .appearance, .controlCenter, .fileTray, .placement, .trash: "DOCK"
        case .stacks, .marketplace, .installed: "WIDGETS"
        case .windowPreviews, .windowSwitcher, .glance, .sharedStyle: "PREVIEW PANELS"
        case .interactions, .gestures, .shortcuts: "INPUT"
        case .about: "ABOUT"
        }
    }
}

@MainActor
enum FDPages {
    static func sections(_ page: FDPageID) -> [FDSection] {
        switch page {
        case .appearance: appearance
        case .controlCenter: controlCenter
        case .fileTray: fileTray
        case .placement: placement
        case .trash: trash
        case .windowPreviews: windowPreviews
        case .sharedStyle: sharedStyle
        case .windowSwitcher: windowSwitcher
        case .glance: glance
        case .gestures: gestures
        case .shortcuts: shortcuts
        case .interactions: interactions
        case .apps: appsContent
        default: []
        }
    }

    static var appsContent: [FDSection] {
        [FDSection(title: "Content", caption: nil, rows: [
            FDRowSpec(title: "Show Running Apps", desc: "Display running apps that aren't pinned") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.showRunningApps }, set: { v in store.update(store.selectedProfileID) { $0.showRunningApps = v } }))
                    .labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Running App Order", desc: "Choose how open apps are sorted in the dock when running apps are shown") { store in
                AnyView(Picker("", selection: Binding(get: { store.active.runningOrder }, set: { v in store.update(store.selectedProfileID) { $0.runningOrder = v } })) {
                    ForEach(FDRunningOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.menu).fixedSize())
            },
            FDRowSpec(title: "Stack Open Apps", desc: "Gather running apps that aren't pinned into one stack. Click it to see them all.") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.stackOpenApps }, set: { v in store.update(store.selectedProfileID) { $0.stackOpenApps = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Include Window-less Apps", desc: "Show running apps that have no open windows", indent: 1, visible: { _ in FDStore.shared.active.showRunningApps }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.windowlessApps }, set: { v in store.update(store.selectedProfileID) { $0.windowlessApps = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Current Space Only", desc: "Limit running apps to those with a window on this desktop", indent: 1, visible: { _ in FDStore.shared.active.showRunningApps }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.runningCurrentSpaceOnly }, set: { v in store.update(store.selectedProfileID) { $0.runningCurrentSpaceOnly = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Separator Before Running Apps", desc: "A divider between pinned and running apps", indent: 1, visible: { _ in FDStore.shared.active.showRunningApps }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.runningSeparator }, set: { v in store.update(store.selectedProfileID) { $0.runningSeparator = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Show Minimized Windows From Menu Bar Apps", desc: "Minimized windows of menu bar and background apps appear as tiles at the end of the dock. Click one to restore it (needs Accessibility).") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.showMinimizedFromMenuBarApps }, set: { v in store.update(store.selectedProfileID) { $0.showMinimizedFromMenuBarApps = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Include Apps Already in the Dock", desc: "Also surface minimized windows of apps that have a dock icon", indent: 1, visible: { _ in FDStore.shared.active.showMinimizedFromMenuBarApps }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.includeDockedMinimized }, set: { v in store.update(store.selectedProfileID) { $0.includeDockedMinimized = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Show Open Group Apps First", desc: "In an app group's menu, apps that are running come first") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.groupOpenFirst }, set: { v in store.update(store.selectedProfileID) { $0.groupOpenFirst = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Ungrouped Windows", desc: "Apps with several windows get a dock tile for each window (needs Accessibility)") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.ungroupedWindows }, set: { v in store.update(store.selectedProfileID) { $0.ungroupedWindows = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Show Window Titles", desc: "Name each window tile after its window", indent: 1, visible: { _ in FDStore.shared.active.ungroupedWindows }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.showWindowTitles }, set: { v in store.update(store.selectedProfileID) { $0.showWindowTitles = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Isolated Apps", desc: "Apps the dock never reads windows from (privacy): no previews, counts or window tiles") { _ in AnyView(FDExcludedApps(kp: \.isolatedApps)) },
            FDRowSpec(title: "Expand Folders", desc: "Clicking a folder opens a panel with its contents, in the style set under Appearance") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.expandFolders }, set: { v in store.update(store.selectedProfileID) { $0.expandFolders = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Show Trash", desc: "Keep Trash at the very end of the dock, after the running apps. Set its options under Dock > Trash.") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.showTrash }, set: { v in store.update(store.selectedProfileID) { $0.showTrash = v } }))
                    .labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Enhanced Running Indicators", desc: "Show a dot per open window (up to three) under running apps") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.enhancedIndicators }, set: { v in store.update(store.selectedProfileID) { $0.enhancedIndicators = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Single Window Dot", desc: "Mark apps with exactly one open window with a dot too", indent: 1, visible: { _ in FDStore.shared.active.enhancedIndicators }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.singleWindowDot }, set: { v in store.update(store.selectedProfileID) { $0.singleWindowDot = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Count Only Current Space Windows", desc: "Dots count only the windows on the desktop you're viewing", indent: 1, visible: { _ in FDStore.shared.active.enhancedIndicators }) { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.countCurrentSpaceOnly }, set: { v in store.update(store.selectedProfileID) { $0.countCurrentSpaceOnly = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRowSpec(title: "Notification Badges", desc: "Show a red badge on app icons with unread notifications (needs Accessibility)") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.active.notificationBadges }, set: { v in store.update(store.selectedProfileID) { $0.notificationBadges = v } })).labelsHidden().toggleStyle(.switch))
            },
            FDRow.slider("Badge Refresh Interval", "How often badges are read", \.badgeInterval, range: 2...30, step: 1, unit: " s", indent: 1, when: { _ in FDStore.shared.active.notificationBadges }),
            FDRowSpec(title: "AppSense", desc: "Auto-switch dock profiles when a linked app is focused. Link apps to a profile above.") { store in
                AnyView(Toggle("", isOn: Binding(get: { store.s.appSense }, set: { store.s.appSense = $0 }))
                    .labelsHidden().toggleStyle(.switch))
            },
        ])]
    }

    static var appearance: [FDSection] {
        [
            FDSection(title: "Dock", caption: nil, rows: [
                FDRow.visual("Dock Style", "Floating pill or a bar across the whole edge", \.dockStyle, kind: "dockStyle"),
                FDRow.toggle("Show Profile Button Before Apps", "A button at the start of the dock that switches profiles", \.showProfileButton),
                FDRow.visual("Color Scheme", "Light or dark for the dock, or follow the system", \.colorScheme, kind: "colorScheme"),
                FDRow.popup("Panel Color Scheme", "Light or dark for previews, the Control Center and other panels", \.panelColorScheme),
                FDRow.toggle("Use 24-Hour Time", "Clocks, weather and sunrise and sunset times in the dock. Off shows 12-hour time.", \.use24Hour),
                FDRow.custom("Accent Color", "Highlights in panels and previews") { _ in FDAccentPicker() },
                FDRow.toggle("Reflective Shelf", "A glossy highlight along the top of the dock", \.reflectiveShelf),
                FDRow.popup("Right-Click Menus", "Native macOS menus or glass cards", \.rightClickMenus),
                FDRow.toggle("Menu Commands", "A submenu with the app's own menu bar commands", \.menuCommands, indent: 1),
            ]),
            FDSection(title: "Icons", caption: nil, rows: [
                FDRow.slider("Ideal Icon Size", "How large icons are drawn", \.iconSize, range: 32...96, step: 1, unit: " pt"),
                FDRow.toggle("Keep Icons at Ideal Size", "Never shrink icons to fit a full dock", \.keepIconsIdeal),
                FDRow.toggle("Live App Icons", "Calendar's icon shows today's date", \.liveAppIcons),
                FDRow.visual("Folder View Style", "How a folder's contents are laid out in its panel", \.folderStyle, kind: "folderStyle"),
                FDRow.popup("Open Folders With", "Finder, or a panel above the dock", \.openFoldersWith),
                FDRow.visual("Open App Indicator", "How a running app is marked under its icon", \.indicator, kind: "indicator"),
                FDRow.toggle("Dim Hidden Apps", "Fade the icons of apps you have hidden", \.dimMinimized),
                FDRow.slider("Dimmed Icon Opacity", "How faint hidden apps look", \.dimOpacity, range: 0.2...0.9, step: 0.05, unit: "", decimals: 2, indent: 1, when: { $0.dimMinimized }),
                FDRow.slider("Dock Text Size", "Size of tooltips above icons", \.dockTextSize, range: 9...16, step: 1, unit: " pt"),
            ]),
            FDSection(title: "Magnification", caption: nil, rows: [
                FDRow.visual("Magnification", "How icons grow as the pointer passes over them", \.magnification, kind: "magnification"),
                FDRow.toggle("Liquid Crest", "A glow follows the icon under the pointer", \.liquidCrest, indent: 1, when: { $0.magnification != .none }),
                FDRow.slider("Magnified Size", "How large the icon under the pointer gets", \.magnifyScale, range: 1.2...2.4, step: 0.05, unit: "×", decimals: 2, indent: 1, when: { $0.magnification != .none }),
                FDRow.slider("Magnification Reach", "How far from the pointer icons start to grow", \.magnifyRadius, range: 60...240, step: 5, unit: " pt", indent: 1, when: { $0.magnification != .none }),
            ]),
            FDSection(title: "Shape", caption: nil, rows: [
                FDRow.visual("Spacing", "Space between icons", \.spacing, kind: "spacing"),
                FDRow.visual("Corners", "How round the dock's corners are", \.corners, kind: "corners", when: { $0.dockStyle == .floating }),
                FDRow.visual("Border", "An outline around the dock", \.border, kind: "border"),
                FDRow.visual("Background Style", "What the dock is made of", \.background, kind: "background"),
                FDRow.slider("Glass Opacity", "How strongly the background shows", \.glassOpacity, range: 0.2...1, step: 0.05, unit: "", decimals: 2),
                FDRow.slider("Glass Contrast", "A faint darkening behind text so panels stay readable over busy windows", \.glassScrim, range: 0...0.3, step: 0.01, unit: "", decimals: 2, when: { $0.background == .liquid || $0.background == .clear }),
                FDRow.slider("Glass Rim", "The bright thin edge of the glass", \.glassRim, range: 0...0.9, step: 0.05, unit: "", decimals: 2, when: { $0.background == .liquid || $0.background == .clear }),
            ]),
        ]
    }

    static var controlCenter: [FDSection] {
        [
            FDSection(title: "Sections", caption: "Click the profile button at the start of the dock to open the Control Center. Type to search every app.", rows: [
                FDRow.toggle("Pinned Apps", "A grid of the active profile's pinned apps and folders", \.ccPinned),
                FDRow.toggle("Running Apps", "A list of running apps with window counts", \.ccRunning),
                FDRow.toggle("Dock Profiles", "Switch dock profiles", \.ccProfiles),
                FDRow.toggle("System", "Volume, mute and the audio devices in use", \.ccSystem),
                FDRow.toggle("Power", "Lock, restart and shut down (restart and shut down ask first)", \.ccPower),
                FDRow.toggle("Quick Actions", "Open dock settings, restart Fluence, quit Fluence", \.ccQuick),
            ]),
            FDSection(title: "Layout", caption: nil, rows: [
                FDRow.slider("Left Column Width", "Width of the pinned and system column", \.ccPanelLeft, range: 200...420, step: 5, unit: " pt"),
                FDRow.slider("Running Apps Width", "Width of the running apps column", \.ccPanelRight, range: 170...380, step: 5, unit: " pt", when: { $0.ccRunning }),
            ]),
        ]
    }

    /// A live sample of the panel, drawn with the same views and the current settings (sample windows, nothing captured).
    static func previewSection(_ mode: FDPreviewModel.Mode) -> FDSection {
        FDSection(title: "Preview", caption: "Updates as you change the options below. Sample windows only.", rows: [
            FDRowSpec(title: "Live Preview", desc: "", fullWidth: true) { _ in AnyView(FDPreviewSample(mode: mode)) },
        ])
    }

    static var windowPreviews: [FDSection] {
        [
            previewSection(.hover),
            FDSection(title: nil, caption: "Previews need Accessibility to list and control windows, and Screen Recording for live thumbnails.", rows: [
                FDRow.toggle("Window Previews", "Hover an app in the dock to see its windows", \.previewsEnabled, onChange: { on in
                    if on { if !AXIsProcessTrusted() { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }; if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() } }
                }),
            ]),
            FDSection(title: "Windows Shown", caption: nil, rows: [
                FDRow.toggle("Current Space Only", "Hide windows that are on other desktops", \.windowsCurrentSpaceOnly, when: { $0.previewsEnabled }),
                FDRow.toggle("Current Monitor Only", "Only windows on the display the pointer is on", \.windowsCurrentMonitorOnly, when: { $0.previewsEnabled }),
                FDRow.toggle("Include Hidden or Minimized", "Show windows of hidden apps and minimized windows", \.windowsIncludeHidden, when: { $0.previewsEnabled }),
                FDRow.toggle("Mark Hidden or Minimized", "A badge on windows that are minimized", \.markHidden, indent: 1, when: { $0.previewsEnabled && $0.windowsIncludeHidden }),
                FDRow.toggle("Dim Hidden or Minimized", "Fade the thumbnail of minimized windows", \.dimHiddenWindows, indent: 1, when: { $0.previewsEnabled && $0.windowsIncludeHidden }),
                FDRow.toggle("Ignore Single-Window Apps", "Skip the panel for apps with one window", \.ignoreSingleWindowApps, when: { $0.previewsEnabled }),
                FDRow.toggle("Placeholder for Windowless Apps", "Show the app icon when there are no windows", \.previewsPlaceholder, when: { $0.previewsEnabled }),
                FDRow.custom("Exclude Apps", "Apps that never show a preview panel", when: { $0.previewsEnabled }) { _ in FDExcludedApps() },
            ]),
            FDSection(title: "Preview Card", caption: nil, rows: [
                FDRow.slider("Maximum Rows", "How many rows of cards before the panel scrolls", \.maxRows, intRange: 1...8, when: { $0.previewsEnabled }),
                FDRow.toggle("Dynamic Image Sizing", "Cards follow each window's shape", \.dynamicImageSizing, when: { $0.previewsEnabled }),
                FDRow.slider("Compact Threshold", "Past this many windows, show a plain list", \.compactThreshold, intRange: 3...20, when: { $0.previewsEnabled }),
                FDRow.toggle("App Header", "Name and memory use above the cards", \.showAppHeader, when: { $0.previewsEnabled }),
                FDRow.slider("Panel Text Size", "Size of titles in the panel", \.panelTextSize, range: 9...18, step: 1, unit: " pt", when: { $0.previewsEnabled }),
            ]),
            FDSection(title: "Window Title", caption: nil, rows: [
                FDRow.popup("Title Visibility", "When a card shows its window's title", \.titleVisibility, when: { $0.previewsEnabled }),
                FDRow.popup("Title Position", "Which corner of the card", \.titlePosition, indent: 1, when: { $0.previewsEnabled && $0.titleVisibility != .never }),
                FDRow.toggle("Pill Style", "Put the title on a glass pill", \.titlePill, indent: 1, when: { $0.previewsEnabled && $0.titleVisibility != .never }),
            ]),
            FDSection(title: "Window Controls", caption: nil, rows: [
                FDRow.popup("Controls Visibility", "When a card shows its buttons", \.controlsVisibility, when: { $0.previewsEnabled }),
                FDRow.custom("Enabled Actions", "Which buttons appear on a card", indent: 1, when: { $0.previewsEnabled && $0.controlsVisibility != .never }) { _ in FDActionPicker() },
                FDRow.toggle("Monochrome", "Plain glass buttons instead of colors", \.monochromeControls, indent: 1, when: { $0.previewsEnabled && $0.controlsVisibility != .never }),
                FDRow.toggle("Pill Style", "Group the buttons on a glass pill", \.controlsPill, indent: 1, when: { $0.previewsEnabled && $0.controlsVisibility != .never }),
                FDRow.slider("Button Size", "Diameter of each button", \.controlSize, range: 12...32, step: 1, unit: " pt", indent: 1, when: { $0.previewsEnabled && $0.controlsVisibility != .never }),
                FDRow.popup("Button Position", "Which corner of the card", \.controlsPosition, indent: 1, when: { $0.previewsEnabled && $0.controlsVisibility != .never }),
            ]),
        ]
    }

    static var windowSwitcher: [FDSection] {
        [
            previewSection(.switcher),
            FDSection(title: nil, caption: "The switcher is started from the keyboard. Accessibility permission is required.", rows: [
                FDRow.toggle("Alt Tab Window Switcher", "Cycle every open window with the initializer key and Tab", \.switcherEnabled),
                FDRow.slider("Preview Timing", "How long the key is held before the panel shows. A quick tap switches to the last window without it.", \.switcherDelay, range: 0...0.6, step: 0.02, unit: " s", decimals: 2, when: { $0.switcherEnabled }),
                FDRow.popup("Window Activation", "When the highlighted window is brought forward", \.windowActivation, when: { $0.switcherEnabled }),
                FDRow.toggle("Type to Search", "Type while the switcher is open to filter windows", \.switcherSearch, when: { $0.switcherEnabled }),
            ]),
            FDSection(title: "Windows Shown", caption: nil, rows: [
                FDRow.toggle("Current Space Only", "Leave out windows on other desktops", \.switcherCurrentSpaceOnly, when: { $0.switcherEnabled }),
                FDRow.toggle("Include Hidden or Minimized", "List minimized windows too", \.switcherIncludeMinimized, when: { $0.switcherEnabled }),
                FDRow.toggle("Pinned Apps First", "Windows of apps pinned in the dock come first", \.switcherPinnedFirst, when: { $0.switcherEnabled }),
            ]),
            FDSection(title: "Placement & Layout", caption: "Card size, titles and controls follow Window Previews and Shared Style.", rows: [
                FDRow.slider("Maximum Rows", "Rows of cards before the switcher scrolls", \.maxRows, intRange: 1...8, when: { $0.switcherEnabled }),
            ]),
        ]
    }

    static var glance: [FDSection] {
        [
            previewSection(.glance),
            FDSection(title: nil, caption: "Glance shows the windows of the app highlighted in macOS's own Command-Tab. Turn it on only if Command is not your switcher key.", rows: [
                FDRow.toggle("Glance", "Previews above the highlighted app while you hold Command-Tab", \.glanceEnabled, onChange: { _ in FDKeys.shared.stop(); FDKeys.shared.start() }),
                FDRow.keyChar("Cycle Windows Key", "Press while holding Command-Tab to step through that app's windows", \.glanceCycleKey, when: { $0.glanceEnabled }),
                FDRow.toggle("Ignore Single-Window Apps", "Skip the panel for apps with one window", \.glanceIgnoreSingle, when: { $0.glanceEnabled }),
            ]),
            FDSection(title: "Windows Shown", caption: "Current Space, monitor and minimized options follow Window Previews.", rows: []),
        ]
    }

    static var gestures: [FDSection] {
        [
            FDSection(title: nil, caption: "Gestures work on a running app's icon in the dock.", rows: [
                FDRow.toggle("Enable Icon Gestures", "Pinch or swipe on an app icon to act on it", \.gesturesEnabled),
                FDRow.popup("Pinch In", "Fingers moving together over an icon", \.pinchIn, when: { $0.gesturesEnabled }),
                FDRow.popup("Pinch Out", "Fingers moving apart over an icon", \.pinchOut, when: { $0.gesturesEnabled }),
                FDRow.popup("Swipe Toward Dock", "A two-finger swipe toward the dock's edge", \.swipeToward, when: { $0.gesturesEnabled }),
            ]),
        ]
    }

    static var shortcuts: [FDSection] {
        [
            FDSection(title: nil, caption: "Shortcuts need Accessibility permission.", rows: [
                FDRow.toggle("Enable Keyboard Shortcuts", "Turn every dock shortcut on or off", \.shortcutsEnabled, onChange: { _ in FDKeys.shared.stop(); FDKeys.shared.start() }),
                FDRow.popup("Initializer Key", "Hold this with a letter or Tab", \.initializerKey, when: { $0.shortcutsEnabled }),
                FDRow.popup("Modifier Key Side", "Which side's key counts", \.modifierSide, when: { $0.shortcutsEnabled }),
            ]),
            FDSection(title: "Window Switching", caption: nil, rows: [
                FDRow.popup("Back Key", "Goes backward while the switcher is open (Shift always works)", \.switcherBackKey, when: { $0.shortcutsEnabled }),
                FDRow.keyChar("Current App Switcher", "Cycle only the front app's windows", \.currentAppKey, when: { $0.shortcutsEnabled }),
                FDRow.keyChar("Preview Navigator", "Open the front app's windows; Q closes, M minimizes, F full-screens the selected one", \.navigatorKey, when: { $0.shortcutsEnabled }),
            ]),
            FDSection(title: "Dock", caption: nil, rows: [
                FDRow.keyChar("Cycle Dock Profiles", "Switch to the next profile", \.cycleProfileKey, when: { $0.shortcutsEnabled }),
                FDRow.keyChar("Open Control Center", "Show or hide the Control Center", \.controlCenterKey, when: { $0.shortcutsEnabled }),
                FDRow.keyChar("Toggle Dock Hidden", "Slide the dock away or back", \.toggleHiddenKey, when: { $0.shortcutsEnabled }),
                FDRow.keyChar("Hide Active App", "Hide the app in front", \.hideActiveKey, when: { $0.shortcutsEnabled }),
                FDRow.toggle("Direct Profile Shortcuts", "Initializer key plus 1 to 9 jumps to that profile", \.directProfileShortcuts, when: { $0.shortcutsEnabled }),
                FDRow.toggle("Letter Navigation", "Initializer key plus a letter jumps to the dock app starting with it", \.letterNavigation, when: { $0.shortcutsEnabled }),
            ]),
        ]
    }

    static var sharedStyle: [FDSection] {
        [
            FDSection(title: "Cards", caption: nil, rows: [
                FDRow.slider("Preview Width", "Width of each window card", \.previewWidth, range: 160...520, step: 10, unit: " pt"),
                FDRow.slider("Selection Opacity", "How strong the highlight on the card under the pointer is", \.selectionOpacity, range: 0.1...1, step: 0.05, unit: "", decimals: 2),
                FDRow.toggle("Show Background", "Glass behind the panel", \.showPreviewBackground),
                FDRow.toggle("Clear Glass", "A sheer pane that shows the wallpaper through, like DockDoor. Off follows the dock's Background Style.", \.clearPanelGlass, indent: 1, when: { $0.showPreviewBackground }),
                FDRow.toggle("Animations", "Fade panels in and out", \.animations),
            ]),
            FDSection(title: "Capture", caption: "Thumbnails need Screen Recording permission.", rows: [
                FDRow.slider("Thumbnail Cache Duration", "How long a captured window is reused", \.cacheDuration, range: 0...120, step: 5, unit: " s"),
                FDRow.popup("Capture Quality", "Higher is sharper and slower", \.captureQuality),
                FDRow.toggle("Live Previews", "Keep thumbnails updating while the panel is open", \.livePreviews),
                FDRow.slider("Image Resolution Scale", "Scale captured images up or down", \.imageScale, range: 0.5...2, step: 0.1, unit: "×", decimals: 1),
            ]),
        ]
    }

    static var fileTray: [FDSection] {
        [
            FDSection(title: nil, caption: "Drop files on the dock to stage them, or scroll over the dock to open the tray.", rows: [
                FDRow.toggle("Enable File Tray", "A shelf with staged files, AirDrop, pinned folders and open apps", \.trayEnabled),
                FDRow.toggle("Scroll to Open", "A two-finger swipe up over the dock opens the shelf; a swipe down closes it", \.trayScrollOpen, when: { $0.trayEnabled }),
                FDRow.toggle("Open on File Drag", "Dragging a file or folder toward the dock opens the shelf", \.openOnFileDrag, when: { $0.trayEnabled }),
                FDRow.popup("Dropping Files on the Dock", "What happens when you drop a file on empty dock space", \.dockDrop, when: { $0.trayEnabled }),
            ]),
            FDSection(title: "File Tray", caption: nil, rows: [
                FDRow.popup("Click Action", "What clicking a staged file does", \.trayClick, when: { $0.trayEnabled }),
                FDRow.toggle("Confirm Before Trash", "Ask before moving a staged file to the Trash", \.trayConfirmTrash, when: { $0.trayEnabled }),
                FDRow.toggle("File Thumbnails", "Show Quick Look thumbnails", \.trayThumbnails, when: { $0.trayEnabled }),
                FDRow.toggle("Keep Files After Restart", "Staged files survive quitting Fluence", \.trayKeepFiles, when: { $0.trayEnabled }),
                FDRow.button("Clear Tray", "Remove every staged file from the tray (the files stay where they are)", label: "Clear", when: { $0.trayEnabled }) { FDStore.shared.trayFiles = [] },
            ]),
            FDSection(title: "Sections", caption: nil, rows: [
                FDRow.toggle("AirDrop Section", "A zone that sends dropped files with AirDrop", \.trayAirDrop, when: { $0.trayEnabled }),
                FDRow.custom("Pinned Folders", "Up to three folders shown beside the tray; they accept drops", when: { $0.trayEnabled }) { _ in FDTrayFolders() },
                FDRow.toggle("Hide Pinned Apps in Open Apps", "The Open Apps page lists only apps that aren't pinned", \.trayHidePinned, when: { $0.trayEnabled }),
            ]),
        ]
    }

    static var placement: [FDSection] {
        [
            FDSection(title: "Dock", caption: nil, rows: [
                FDRow.popup("Dock Orientation", "Which screen edge the dock sits on", \.edge),
                FDRow.slider("Screen Margin", "Gap between the dock and the screen edge", \.screenMargin, range: 0...40, step: 1, unit: " pt", when: { $0.dockStyle == .floating }),
                FDRow.toggle("Auto-Hide", "Slide the dock away until the pointer touches its screen edge", \.autoHide, onChange: { _ in FDController.shared.relayout() }),
                FDRow.custom("Dock Display", "Which display shows the dock") { _ in FDDisplayPicker() },
                FDRow.toggle("Show Menu Bar Icon", "A menu bar item with profiles and settings", \.menuBarIcon),
                FDRow.toggle("Avoid Dock Overlap", "Windows that reach into the dock are trimmed to end at its edge when they open, move or resize. Needs Accessibility.", \.avoidOverlap, onChange: { on in
                    if on, !AXIsProcessTrusted() { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                    FDOverlap.shared.stop(); FDOverlap.shared.start()
                }),
                FDRow.custom("Accessibility", "Avoid Dock Overlap can only move windows once Fluence has Accessibility access", indent: 1, when: { $0.avoidOverlap }) { _ in FDAccessibilityStatus() },
                FDRow.toggle("Flush to Dock", "No gap between a trimmed window and the dock", \.flushToDock, indent: 1, when: { $0.avoidOverlap }),
                FDRow.custom("Never Resize These Apps", "Apps Avoid Dock Overlap leaves alone", indent: 1, when: { $0.avoidOverlap }) { _ in FDExcludedApps(kp: \.noResizeApps) },
                FDRow.toggle("Hide in Fullscreen", "The dock stays out of full-screen Spaces, like the macOS Dock", \.hideInFullscreen),
            ]),
            FDSection(title: "Native Dock", caption: nil, rows: [
                FDRow.toggle("Hide Native Dock", "Hides the macOS Dock while Fluence Dock runs. This changes Dock preferences and restarts the Dock process.", \.hideNativeDock),
                FDRow.popup("Native Dock Position", "Where the macOS Dock sits while it is showing", \.nativeDockPosition, when: { !$0.hideNativeDock }),
                FDRow.toggle("Restore Native Dock on Quit", "Give the macOS Dock back when Fluence quits, so the Mac is never left without one", \.restoreNativeOnQuit, indent: 1, when: { $0.hideNativeDock }),
                FDRow.custom("Native Dock Status", "", when: { _ in true }) { _ in
                    Text(FDNativeDock.isHidden ? "Hidden by Fluence" : "Showing").font(.system(size: 12)).foregroundStyle(.secondary)
                },
            ]),
            FDSection(title: "System", caption: nil, rows: [
                FDRow.custom("Launch on Login", "Open Fluence when you log in") { _ in FDLoginToggle() },
            ]),
        ]
    }

    static var trash: [FDSection] {
        [FDSection(title: nil, caption: nil, rows: [
            FDRow.custom("Trash Access", "Whether Fluence can see what is in the Trash") { _ in FDTrashAccessRow() },
            FDRow.toggle("Confirm Before Emptying", "Ask before the Trash is emptied", \.confirmEmptyTrash),
            FDRow.toggle("Click Opens Trash Menu", "Clicking shows the newest items with Open and Empty instead of opening Finder", \.trashClickMenu),
            FDRow.custom("Empty Trash Icon", "A custom image for the empty Trash") { _ in FDTrashIconRow(full: false) },
            FDRow.custom("Full Trash Icon", "A custom image for the full Trash") { _ in FDTrashIconRow(full: true) },
        ])]
    }

    static var interactions: [FDSection] {
        [
            FDSection(title: "Panels", caption: nil, rows: [
                FDRow.popup("Open Panels With", "How an app's window previews open", \.openPanelsWith),
                FDRow.toggle("Instant Hover", "Panels and tooltips open with no delay", \.instantHover, indent: 1, when: { $0.openPanelsWith == .hover }),
                FDRow.slider("Panel Hide Delay", "How long a panel lingers after the pointer leaves", \.panelHideDelay, range: 0...1.5, step: 0.05, unit: " s", decimals: 2, indent: 1),
                FDRow.popup("Panel Animation", "How panels appear", \.panelAnimation, indent: 1),
                FDRow.slider("Hover Delay", "How long to rest on an icon before its panel opens", \.previewDelay, range: 0...1, step: 0.05, unit: " s", decimals: 2, indent: 1, when: { $0.openPanelsWith == .hover }),
                FDRow.slider("Long Press Delay", "How long to hold a click", \.longPressDelay, range: 0.2...1.5, step: 0.05, unit: " s", decimals: 2, indent: 1, when: { $0.openPanelsWith == .longPress }),
            ]),
            FDSection(title: "Clicking", caption: nil, rows: [
                FDRow.popup("Click Active App", "What clicking the app that is already in front does", \.clickActive),
                FDRow.popup("Middle Click Action", "What a middle click on an app icon does", \.middleClick),
                FDRow.toggle("Confirm Before Removing Items", "Ask before an item is taken off the dock", \.confirmRemove),
            ]),
            FDSection(title: "Window Actions", caption: "Both need Accessibility permission.", rows: [
                FDRow.toggle("Minimize Into Dock (Experimental)", "Minimizing a window (yellow button, Command-M, or a preview's button) flies it into its app's dock icon", \.minimizeIntoDock, onChange: { _ in FDKeys.shared.stop(); FDKeys.shared.start() }),
                FDRow.toggle("Quit After Last Window Closes", "An app with no windows left quits", \.quitAfterLastWindow, onChange: { _ in FDKeys.shared.stop(); FDKeys.shared.start() }),
            ]),
            FDSection(title: "Animation & Feedback", caption: nil, rows: [
                FDRow.slider("Animation Speed", "How fast dock animations run", \.animationSpeed, range: 0.5...2, step: 0.1, unit: "×", decimals: 1),
                FDRow.toggle("Bounce Animation", "Icons bounce while an app launches", \.bounceOnLaunch),
                FDRow.toggle("Haptic Feedback", "A tap on the trackpad when you click an icon", \.haptics),
                FDRow.toggle("Hover Haptics", "A tick as the pointer moves from icon to icon", \.hoverHaptics),
                FDRow.custom("Apps That Never Bounce", "Apps whose icon stays still while launching", indent: 1, when: { $0.bounceOnLaunch }) { _ in FDExcludedApps(kp: \.neverBounceApps) },
                FDRow.slider("Scroll Sensitivity", "How far a scroll over stacks or the dock must go", \.scrollSensitivity, range: 0.5...3, step: 0.1, unit: "×", decimals: 1),
                FDRow.toggle("Tooltips", "Show the item's name above it", \.tooltips),
                FDRow.popup("Tooltip Style", "Whether the name floats in or appears instantly", \.tooltipStyle, indent: 1, when: { $0.tooltips }),
            ]),
        ]
    }
}

struct FDLoginToggle: View {
    @State private var on = false
    var body: some View {
        Toggle("", isOn: Binding(get: { on }, set: { v in
            FDLogin.set(v)
            on = FDLogin.isOn
        })).labelsHidden().toggleStyle(.switch)
        .onAppear { on = FDLogin.isOn }
    }
}

struct FDActionPicker: View {
    private let store = FDStore.shared
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
            ForEach(FDWindowAction.allCases, id: \.self) { a in
                let on = store.s.enabledActions.contains(a)
                Button {
                    if on { store.s.enabledActions.removeAll { $0 == a } } else { store.s.enabledActions.append(a); store.s.enabledActions.sort { $0.rawValue < $1.rawValue } }
                } label: {
                    Image(systemName: a.symbol).font(.system(size: 11, weight: .bold)).frame(width: 28, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7).fill(on ? a.color.opacity(0.85) : Color.white.opacity(0.08)))
                        .foregroundStyle(on ? Color.black.opacity(0.7) : Color.secondary)
                }.buttonStyle(.plain).help(a.title)
            }
        }
    }
}

struct FDExcludedApps: View {
    var kp: WritableKeyPath<FDSettings, [String]> = \.excludedPreviewApps
    private let store = FDStore.shared
    var body: some View {
        HStack(spacing: 6) {
            ForEach(store.s[keyPath: kp], id: \.self) { id in
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                        .help("Click to include \(url.deletingPathExtension().lastPathComponent) again")
                        .onTapGesture { store.s[keyPath: kp].removeAll { $0 == id } }
                }
            }
            Button("Add App…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, !store.s[keyPath: kp].contains(id) {
                    store.s[keyPath: kp].append(id)
                }
            }.buttonStyle(.bordered)
        }
    }
}

struct FDAccentPicker: View {
    private let store = FDStore.shared
    var body: some View {
        HStack {
            ColorPicker("", selection: Binding(get: { store.s.accent }, set: { c in
                let n = NSColor(c).usingColorSpace(.sRGB) ?? .systemBlue
                store.s.accentHex = String(format: "%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255))
            }), supportsOpacity: false).labelsHidden()
            if !store.s.accentHex.isEmpty { Button("Reset") { store.s.accentHex = "" }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

struct FDDisplayPicker: View {
    private let store = FDStore.shared
    var body: some View {
        Picker("", selection: Binding(get: { store.s.dockDisplay }, set: { store.s.dockDisplay = $0 })) {
            Text("Main Display").tag("main")
            ForEach(NSScreen.screens, id: \.localizedName) { Text($0.localizedName).tag($0.localizedName) }
        }.labelsHidden().pickerStyle(.menu).fixedSize()
    }
}

struct FDTrashIconRow: View {
    let full: Bool
    private let store = FDStore.shared
    var body: some View {
        let path = full ? store.s.trashFullIcon : store.s.trashEmptyIcon
        HStack {
            if !path.isEmpty { Button("Reset") { set("") }.buttonStyle(.bordered) }
            Button("Choose…") {
                let p = NSOpenPanel(); p.allowedContentTypes = [.image]
                guard p.runModal() == .OK, let u = p.url else { return }
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Fluence Launcher/DockImages", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent("trash-\(full ? "full" : "empty").\(u.pathExtension)")
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.copyItem(at: u, to: dest)) != nil { set(dest.path) }
            }.buttonStyle(.bordered)
        }
    }
    private func set(_ p: String) { if full { store.s.trashFullIcon = p } else { store.s.trashEmptyIcon = p }; FDApps.shared.dropIcons(); FDController.shared.rebuildTiles() }
}

struct FDTrashAccessRow: View {
    private let store = FDStore.shared
    var body: some View {
        let ok = FDApps.shared.trashAccess
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(ok ? .green : .orange)
            if ok { Text("Can read the Trash").font(.system(size: 12)).foregroundStyle(.secondary) }
            else {
                Text(store.s.trashAskFinder ? "Asking Finder" : "No access").font(.system(size: 12)).foregroundStyle(.secondary)
                Button(store.s.trashAskFinder ? "Stop" : "Ask Finder Instead") { store.s.trashAskFinder.toggle(); FDApps.shared.updateTrashState() }.buttonStyle(.bordered)
                Button("Full Disk Access…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }.buttonStyle(.bordered)
            }
        }
    }
}

struct FDAccessibilityStatus: View {
    var body: some View {
        let ok = AXIsProcessTrusted()
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(ok ? .green : .orange)
            Text(ok ? "Granted" : "Not granted").font(.system(size: 12)).foregroundStyle(.secondary)
            if !ok { Button("Open Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }.buttonStyle(.bordered) }
        }
    }
}
