import SwiftUI

// Settings › Fluence Notch: the parts that are easier to choose by seeing them. Pages to add, remove and reorder, the
// dashboard's toggles and widget slots, and small pictures for the choices elsewhere on the page.

/// The sections of the Fluence Notch settings page.
enum NotchSettingsTab: String, CaseIterable, Identifiable {
    case lookAndFeel, pages, profiles, modules
    var id: String { rawValue }

    var title: String {
        switch self {
        case .lookAndFeel: String(localized: "Look & Feel")
        case .pages: String(localized: "Pages")
        case .profiles: String(localized: "Profiles")
        case .modules: String(localized: "Modules")
        }
    }

    var symbol: String {
        switch self {
        case .lookAndFeel: "paintbrush.pointed"
        case .pages: "rectangle.stack"
        case .profiles: "person.2"
        case .modules: "square.grid.3x3"
        }
    }
}

/// Picks which profile the Pages and Dashboard settings edit. Starts on the active one.
struct NotchProfilePicker: View {
    @Binding var profileID: UUID
    @State private var store = NotchProfileStore.shared

    var body: some View {
        Picker(String(localized: "Editing profile"), selection: $profileID) {
            ForEach(store.profiles) { profile in
                Label(profile.id == store.activeID ? String(localized: "\(profile.name) (active)") : profile.name, systemImage: profile.symbol)
                    .tag(profile.id)
            }
        }
        .accessibilityIdentifier("notch-settings-editing-profile")
    }
}

// MARK: - Pages

/// Add, remove and reorder the notch's pages, with a picture of the navigation pill as it will look.
struct NotchPagesSection: View {
    let profileID: UUID
    @State private var store = NotchProfileStore.shared
    @State private var dragging: NotchModuleID?

    private var profile: NotchProfile? { store.profiles.first { $0.id == profileID } }
    private func update(_ change: (inout NotchProfile) -> Void) { store.update(profileID, change) }

    var body: some View {
        if let profile {
            let shown = profile.visibleModules
            let hidden = profile.modules.filter { profile.hiddenModules.contains($0) }
            Section {
                NotchPillPreview(modules: shown, selected: profile.defaultModule)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                ForEach(Array(shown.enumerated()), id: \.element) { index, module in
                    NotchPageRow(module: module, isDefault: module == profile.defaultModule) {
                        HStack(spacing: 2) {
                            Button { move(module, by: -1) } label: { Image(systemName: "chevron.up") }
                                .disabled(index == 0)
                                .accessibilityLabel(String(localized: "Move \(module.plainTitle) Up"))
                            Button { move(module, by: 1) } label: { Image(systemName: "chevron.down") }
                                .disabled(index == shown.count - 1)
                                .accessibilityLabel(String(localized: "Move \(module.plainTitle) Down"))
                            Button {
                                withAnimation { update { $0.hiddenModules.insert(module) } }
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .disabled(shown.count == 1)
                            .help(String(localized: "Remove from the notch"))
                            .accessibilityLabel(String(localized: "Remove \(module.plainTitle)"))
                            .accessibilityIdentifier("notch-page-remove-" + module.rawValue)
                        }
                        .buttonStyle(.borderless)
                    }
                    .onDrag {
                        dragging = module
                        return NSItemProvider(object: module.rawValue as NSString)
                    }
                    .onDrop(of: [.text], delegate: NotchPageDropDelegate(target: module, dragging: $dragging) { from, to in
                        withAnimation { reorder(from, to) }
                    })
                }
            } header: {
                Text("In the Notch")
            } footer: {
                Text("Drag a page, or use the arrows, to change its place in the navigation pill. A page you remove keeps its data and settings; add it back any time.")
            }

            Section {
                if hidden.isEmpty {
                    Text("Every page is in the notch.").foregroundStyle(.secondary)
                }
                ForEach(hidden) { module in
                    NotchPageRow(module: module, isDefault: false, draggable: false) {
                        Button {
                            withAnimation { update { $0.hiddenModules.remove(module) } }
                        } label: {
                            Label(String(localized: "Add"), systemImage: "plus.circle.fill").foregroundStyle(.green)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "Add \(module.plainTitle)"))
                        .accessibilityIdentifier("notch-page-add-" + module.rawValue)
                    }
                    .opacity(0.75)
                }
            } header: {
                Text("Available Pages")
            }

            Section {
                Picker(String(localized: "Opens on"), selection: Binding(get: { profile.defaultModule }, set: { value in update { $0.defaultModule = value } })) {
                    ForEach(shown) { Label($0.plainTitle, systemImage: $0.symbol).tag($0) }
                }
                .accessibilityIdentifier("notch-settings-opens-on")
                Toggle(String(localized: "Reopen the last page used instead"), isOn: Binding(get: { profile.rememberLastModule },
                                                                                      set: { value in update { $0.rememberLastModule = value } }))
            } header: {
                Text("When the Notch Opens")
            }
        }
    }

    private func move(_ module: NotchModuleID, by offset: Int) {
        guard let profile else { return }
        let shown = profile.visibleModules
        guard let index = shown.firstIndex(of: module), shown.indices.contains(index + offset) else { return }
        withAnimation { reorder(module, shown[index + offset]) }
    }

    /// Puts `module` where `target` is, in the full order (hidden pages keep their places).
    private func reorder(_ module: NotchModuleID, _ target: NotchModuleID) {
        guard module != target else { return }
        update { profile in
            guard let from = profile.modules.firstIndex(of: module), let to = profile.modules.firstIndex(of: target) else { return }
            profile.modules.remove(at: from)
            profile.modules.insert(module, at: to)
        }
    }
}

private struct NotchPageDropDelegate: DropDelegate {
    let target: NotchModuleID
    @Binding var dragging: NotchModuleID?
    let move: (NotchModuleID, NotchModuleID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        move(dragging, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// One page: its icon in its color, name, what it's for, and the controls passed in.
private struct NotchPageRow<Accessory: View>: View {
    let module: NotchModuleID
    let isDefault: Bool
    var draggable = true
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).font(.system(size: 11))
                .opacity(draggable ? 1 : 0)
                .accessibilityHidden(true)
            Image(systemName: module.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(module.tint == .white ? Color.primary : module.tint)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill((module.tint == .white ? Color.gray : module.tint).opacity(0.16)))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(module.title).font(.body.weight(.medium))
                    if isDefault {
                        Text("Opens first").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18))).foregroundStyle(Color.accentColor)
                    }
                }
                Text(module.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            accessory
        }
        .contentShape(Rectangle())
    }
}

/// A picture of the navigation pill under the notch, with the pages in their order.
struct NotchPillPreview: View {
    let modules: [NotchModuleID]
    let selected: NotchModuleID

    var body: some View {
        VStack(spacing: 6) {
            // The bottom of the open notch, fading from black into glass, with the pill floating under it.
            UnevenRoundedRectangle(bottomLeadingRadius: 16, bottomTrailingRadius: 16)
                .fill(LinearGradient(colors: [.black, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                .frame(width: 420, height: 26)
            HStack(spacing: 0) {
                ForEach(modules) { module in
                    HStack(spacing: 4) {
                        Image(systemName: module.symbol).font(.system(size: 11, weight: .semibold))
                        if module == selected { Text(module.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(module == selected ? (module.tint == .white ? Color.white : module.tint) : Color.white.opacity(0.55))
                    .padding(.horizontal, module == selected ? 8 : 0)
                    .frame(height: 24)
                    .background { if module == selected { Capsule().fill((module.tint == .white ? Color.white : module.tint).opacity(0.18)) } }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 6)
            .frame(width: min(CGFloat(modules.count) * 34 + 70, 470), height: 32)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .glassEffect(.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.45, blue: 0.82), Color(red: 0.88, green: 0.58, blue: 0.62)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)))
        .environment(\.colorScheme, .dark)
        .animation(FluenceMotion.pop, value: modules)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Navigation preview: \(modules.map(\.plainTitle).joined(separator: ", "))"))
        .accessibilityIdentifier("notch-settings-pill-preview")
    }
}

// MARK: - Dashboard

/// The dashboard page's own setup for a profile: quick toggles, widget slots and the launcher's layout.
struct NotchDashboardSettingsSection: View {
    let profileID: UUID
    @State private var store = NotchProfileStore.shared

    private var profile: NotchProfile? { store.profiles.first { $0.id == profileID } }
    private func update(_ change: (inout NotchProfile) -> Void) { store.update(profileID, change) }

    var body: some View {
        if let profile {
            Section {
                LabeledContent(String(localized: "Quick toggles")) {
                    HStack(spacing: 8) {
                        ForEach(NotchQuickToggle.allCases) { toggle in
                            let on = profile.quickToggles.contains(toggle)
                            Button {
                                update { if on { $0.quickToggles.removeAll { $0 == toggle } } else { $0.quickToggles.append(toggle) } }
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: toggle.symbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                                        .foregroundStyle(on ? .white : .secondary)
                                    Text(toggle.title).font(.system(size: 9.5)).lineLimit(1).foregroundStyle(on ? .primary : .secondary)
                                }
                                .frame(width: 58)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(toggle.title)
                            .accessibilityValue(on ? String(localized: "On") : String(localized: "Off"))
                            .accessibilityIdentifier("notch-settings-toggle-" + toggle.rawValue)
                        }
                    }
                }
                LabeledContent(String(localized: "Widget slots")) {
                    HStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { index in
                            NotchSlotPicker(profileID: profileID, index: index)
                        }
                    }
                }
                LabeledContent(String(localized: "Launcher")) {
                    NotchVisualChoice(selection: Binding(get: { profile.launcherLayout }, set: { value in update { $0.launcherLayout = value } }),
                                      options: NotchLauncherLayout.allCases) { option in
                        switch option {
                        case .icons: String(localized: "Icons")
                        case .list: String(localized: "List")
                        case .paged: String(localized: "Pages")
                        }
                    } picture: { option in
                        NotchLauncherSketch(layout: option)
                    }
                }
            } header: {
                Text("Dashboard Page")
            } footer: {
                Text("Hide Desktop restarts Finder to apply. Bluetooth turns the radio off for every device, keyboards and mice included. Apps and folders for the launcher are added from the dashboard with +, or by dropping them on it.")
            }
        }
    }
}

/// One dashboard widget slot: shows the widget it holds and offers every other.
private struct NotchSlotPicker: View {
    let profileID: UUID
    let index: Int
    @State private var store = NotchProfileStore.shared

    var body: some View {
        let widgets = DockBarController.shared.notchWidgets
        let current = store.profiles.first { $0.id == profileID }?.widgetSlots[safe: index] ?? ""
        let widget = widgets.first { $0.id == current }
        Menu {
            ForEach(widgets, id: \.id) { option in
                Button { set(option.id) } label: { Label(option.title, systemImage: option.symbol) }
            }
            Divider()
            Button(String(localized: "Empty Slot")) { set("") }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: widget?.symbol ?? "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(widget == nil ? .secondary : .primary)
                Text(widget?.title ?? String(localized: "Empty")).font(.system(size: 9.5)).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(width: 74, height: 54)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.secondary.opacity(widget == nil ? 0.4 : 0.2), style: StrokeStyle(lineWidth: 1, dash: widget == nil ? [4, 3] : [])))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "Slot \(index + 1): \(widget?.title ?? String(localized: "Empty"))"))
        .accessibilityIdentifier("notch-settings-slot-\(index)")
    }

    private func set(_ id: String) {
        store.update(profileID) { profile in
            if profile.widgetSlots.indices.contains(index) { profile.widgetSlots[index] = id }
        }
    }
}

// MARK: - Visual choice

/// A row of small pictures to choose between, the chosen one outlined.
struct NotchVisualChoice<Option: Hashable, Picture: View>: View {
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    @ViewBuilder let picture: (Option) -> Picture

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options, id: \.self) { option in
                let chosen = option == selection
                Button { selection = option } label: {
                    VStack(spacing: 5) {
                        picture(option)
                            .frame(width: 84, height: 52)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.85)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(chosen ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: chosen ? 2.5 : 1))
                        Text(title(option)).font(.caption).foregroundStyle(chosen ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}

// MARK: - Sketches

struct NotchLauncherSketch: View {
    let layout: NotchLauncherLayout

    var body: some View {
        Group {
            switch layout {
            case .icons:
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(12), spacing: 5), count: 4), spacing: 5) {
                    ForEach(0..<8, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 3).fill(Self.colors[index % Self.colors.count]).frame(width: 12, height: 12)
                    }
                }
            case .list:
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<4, id: \.self) { index in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(Self.colors[index]).frame(width: 7, height: 7)
                            Capsule().fill(Color.white.opacity(0.5)).frame(width: CGFloat(30 + index * 6), height: 3)
                        }
                    }
                }
            case .paged:
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        ForEach(0..<4, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 3).fill(Self.colors[index]).frame(width: 12, height: 12)
                        }
                    }
                    HStack(spacing: 3) {
                        Circle().fill(.white).frame(width: 4)
                        Circle().fill(.white.opacity(0.35)).frame(width: 4)
                        Circle().fill(.white.opacity(0.35)).frame(width: 4)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    static let colors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red]
}

/// The notch on a screen for each display choice: which screen it goes to.
struct NotchDisplaySketch: View {
    let choice: NotchDisplayChoice

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            screen(laptop: true, chosen: choice == .automatic, pointer: false)
            screen(laptop: false, chosen: choice == .main || choice == .pointer, pointer: choice == .pointer)
        }
        .accessibilityHidden(true)
    }

    private func screen(laptop: Bool, chosen: Bool, pointer: Bool) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            if chosen {
                UnevenRoundedRectangle(bottomLeadingRadius: 2, bottomTrailingRadius: 2).fill(Color.accentColor).frame(width: 12, height: 4)
            } else if laptop {
                UnevenRoundedRectangle(bottomLeadingRadius: 2, bottomTrailingRadius: 2).fill(Color.white.opacity(0.4)).frame(width: 8, height: 3)
            }
            if pointer {
                Image(systemName: "cursorarrow").font(.system(size: 9)).foregroundStyle(.white).offset(x: 6, y: 14)
            }
        }
        .frame(width: laptop ? 30 : 40, height: laptop ? 20 : 28)
    }
}

/// A few bars of the visualizer style.
struct NotchVisualizerSketch: View {
    let style: NotchVisualizerStyle
    private let levels: [CGFloat] = [0.35, 0.75, 0.5, 0.95, 0.6, 0.4, 0.8, 0.3, 0.55]

    var body: some View {
        Group {
            switch style {
            case .bars:
                HStack(alignment: .center, spacing: 3) {
                    ForEach(levels.indices.prefix(6), id: \.self) { index in
                        Capsule().fill(Color.pink.gradient).frame(width: 4, height: 28 * levels[index])
                    }
                }
            case .spectrum:
                Path { path in
                    let width: CGFloat = 60, height: CGFloat = 28
                    path.move(to: CGPoint(x: 0, y: height))
                    for (index, level) in levels.enumerated() {
                        path.addLine(to: CGPoint(x: width * CGFloat(index) / CGFloat(levels.count - 1), y: height * (1 - level)))
                    }
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [.pink, .pink.opacity(0.15)], startPoint: .top, endPoint: .bottom))
                .frame(width: 60, height: 28)
            case .off:
                Image(systemName: "waveform.slash").font(.system(size: 18)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .accessibilityHidden(true)
    }
}

/// One Pomodoro cycle drawn to scale: focus blocks, short breaks, and the long break at the end.
struct NotchPomodoroCycleSketch: View {
    let work: Int
    let shortBreak: Int
    let longBreak: Int
    let cycles: Int

    var body: some View {
        let segments: [(minutes: Int, color: Color)] = (0..<cycles).flatMap { index -> [(Int, Color)] in
            index == cycles - 1 ? [(work, .tomato), (longBreak, .green)] : [(work, .tomato), (shortBreak, .mint)]
        }
        let total = max(segments.reduce(0) { $0 + $1.minutes }, 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        RoundedRectangle(cornerRadius: 3).fill(segment.color.gradient)
                            .frame(width: max(proxy.size.width * CGFloat(segment.minutes) / CGFloat(total) - 2, 2))
                    }
                }
            }
            .frame(height: 14)
            HStack(spacing: 14) {
                legend(.tomato, String(localized: "Focus"))
                legend(.mint, String(localized: "Short break"))
                legend(.green, String(localized: "Long break"))
                Spacer()
                Text(String(localized: "One cycle: \(NotchFormat.duration(Double(total * 60)))")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "One cycle: \(cycles) focus sessions of \(work) minutes, then a \(longBreak)-minute long break"))
    }

    private func legend(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The day from waking to bedtime on a 24-hour bar.
struct NotchDaySketch: View {
    let wake: Int
    let bedtime: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let start = CGFloat(wake) / 1440 * width
                let end = CGFloat(bedtime) / 1440 * width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    if end > start {
                        Capsule().fill(LinearGradient(colors: [.orange, .yellow, .indigo], startPoint: .leading, endPoint: .trailing))
                            .frame(width: end - start).offset(x: start)
                    } else {
                        Capsule().fill(Color.indigo.opacity(0.6)).frame(width: width - start).offset(x: start)
                        Capsule().fill(Color.indigo.opacity(0.6)).frame(width: end)
                    }
                }
            }
            .frame(height: 10)
            HStack {
                Text("12 AM"); Spacer(); Text("6 AM"); Spacer(); Text("12 PM"); Spacer(); Text("6 PM"); Spacer(); Text("12 AM")
            }
            .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .accessibilityHidden(true)
    }
}

/// The week with a profile's scheduled times shaded.
struct NotchScheduleSketch: View {
    let rules: [NotchScheduleRule]

    var body: some View {
        VStack(spacing: 3) {
            ForEach(1...7, id: \.self) { weekday in
                HStack(spacing: 6) {
                    Text(Calendar.current.veryShortWeekdaySymbols[weekday - 1]).font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 12)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.12))
                            ForEach(rules.filter { $0.enabled && $0.weekdays.contains(weekday) }) { rule in
                                let width = proxy.size.width
                                if rule.startMinutes < rule.endMinutes {
                                    Capsule().fill(Color.accentColor.opacity(0.8))
                                        .frame(width: CGFloat(rule.endMinutes - rule.startMinutes) / 1440 * width)
                                        .offset(x: CGFloat(rule.startMinutes) / 1440 * width)
                                } else {
                                    Capsule().fill(Color.accentColor.opacity(0.8))
                                        .frame(width: CGFloat(1440 - rule.startMinutes) / 1440 * width)
                                        .offset(x: CGFloat(rule.startMinutes) / 1440 * width)
                                }
                            }
                        }
                    }
                    .frame(height: 7)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
