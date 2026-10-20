import SwiftUI

/// The open notch: a header in the black band beside the camera housing, the module tabs, and the chosen module.
struct NotchDashboardShell: View {
    let notchHeight: CGFloat
    /// A pill has no camera housing, so its header has no gap in the middle and sits a little taller.
    var isPill = false
    @Environment(\.notchController) private var injected
    private var controller: NotchController { injected ?? NotchController.shared }
    private let profiles = NotchProfileStore.shared

    /// The black band at the top of the open notch. At least as tall as the notch, so the housing disappears into it.
    static func headerHeight(notchHeight: CGFloat, isPill: Bool = false) -> CGFloat { isPill ? 44 : max(notchHeight, 32) + 4 }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: Self.headerHeight(notchHeight: notchHeight, isPill: isPill))
            VStack(spacing: 0) {
                ZStack {
                    if let widgetID = controller.openWidgetID,
                       let widget = controller.services.widgets.notchWidgets.first(where: { $0.id == widgetID }) {
                        NotchWidgetDetail(widget: widget)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        moduleView(controller.module)
                            .id(controller.module)
                            .transition(.blurReplace)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, NotchLayout.sideInset)
                .padding(.top, NotchLayout.edge)
                .padding(.bottom, NotchLayout.edge)
            }
            .notchContent()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-dashboard")
    }

    // MARK: Header

    private var header: some View {
        // The middle of the band is the notch itself, so nothing is placed there.
        let notchWidth = isPill ? 0 : (controller.metrics?.notchSize.width ?? 190) + NotchLayout.gap * 2
        return HStack(spacing: 0) {
            profileMenu
            Spacer(minLength: 0)
            if isPill {
                NotchPillGlance()
                Spacer(minLength: 0)
            } else {
                Color.clear.frame(width: notchWidth, height: 1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 4) {
                if FocusBridge.shared.isOn || FocusBridge.shared.systemFocusName != nil {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.indigo)
                        .frame(width: 26, height: 26)
                        .help(FocusBridge.shared.systemFocusName ?? String(localized: "Focus is on"))
                        .accessibilityLabel(String(localized: "Focus is on"))
                }
                NotchHeaderButton(symbol: controller.pinned ? "pin.fill" : "pin",
                                  label: controller.pinned ? String(localized: "Unpin") : String(localized: "Keep Open"),
                                  tint: controller.pinned ? .yellow : nil, identifier: "notch-pin") {
                    controller.pinned.toggle()
                }
                NotchHeaderButton(symbol: "moon.zzz", label: String(localized: "Snooze"), identifier: "notch-snooze") {
                    controller.snooze()
                }
                NotchHeaderButton(symbol: "gearshape", label: String(localized: "Notch Settings"), identifier: "notch-settings") {
                    controller.collapse()
                    SettingsNavigator.shared.request = "notch"
                    AppDelegate.shared?.openSettings()
                }
            }
        }
        // Lined up with the content's edges, clear of the band's curved shoulders.
        .padding(.horizontal, NotchLayout.sideInset)
    }

    private var profileMenu: some View {
        Menu {
            ForEach(profiles.profiles) { profile in
                Button {
                    profiles.activate(profile.id)
                } label: {
                    Label(profile.name, systemImage: profile.id == profiles.activeID ? "checkmark" : profile.symbol)
                }
            }
            Divider()
            Button(String(localized: "Edit Profiles…")) {
                controller.collapse()
                SettingsNavigator.shared.request = "notch"
                AppDelegate.shared?.openSettings()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: profiles.active.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                Text(profiles.active.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .heavy)).opacity(0.5)
            }
            .padding(.leading, 3)
            .padding(.trailing, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .foregroundStyle(.white.opacity(0.92))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "Profile: \(profiles.active.name)"))
        .accessibilityIdentifier("notch-profile-menu")
    }

    // MARK: Tabs

    // MARK: Modules

    @ViewBuilder
    private func moduleView(_ module: NotchModuleID) -> some View {
        switch module {
        case .dashboard: NotchHomeView()
        case .dailyReport: NotchDailyReportView()
        case .media: NotchMediaView()
        case .calendar: NotchCalendarView()
        case .todo: NotchTodoView()
        case .notes: NotchNotesView()
        case .pomodoro: NotchPomodoroView()
        case .dayProgress: NotchDayProgressView()
        case .screenTime: NotchScreenTimeView()
        case .health: NotchHealthView()
        case .weather: NotchWeatherView()
        case .notifications: NotchNotificationsView()
        case .messages: NotchMessagesView()
        case .developer: NotchDeveloperView()
        case .wallhaven: NotchWallhavenView()
        case .jarvis: NotchJarvisView()
        }
    }
}

/// A quiet glyph button in the black band.
private struct NotchHeaderButton: View {
    let symbol: String
    let label: String
    var tint: Color?
    let identifier: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint ?? .white.opacity(hovering ? 1 : 0.62))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressStyle())
        .onHover { hovering = $0 }
        .animation(FluenceMotion.hover, value: hovering)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// One module's tab: its icon, and its name beside it while selected. The selection pill slides between tabs.
private struct NotchTab: View {
    let module: NotchModuleID
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: module.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? AnyShapeStyle(module.tint == .white ? Color.primary : module.tint)
                                              : AnyShapeStyle(Color.primary.opacity(hovering ? 0.95 : 0.75)))
                    .shadow(color: .black.opacity(0.5), radius: 1.5, y: 0.5)
                    .frame(width: 16)
                    .overlay(alignment: .topTrailing) {
                        if module == .notifications, NotificationHub.shared.unread > 0, NotchProfileStore.shared.active.visibleModules.contains(.notifications) {
                            Circle().fill(.red).frame(width: 6, height: 6).offset(x: 3, y: -2)
                        }
                    }
                if selected {
                    Text(module.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                }
            }
            .padding(.horizontal, selected ? 10 : 6)
            .frame(height: 30)
            .background {
                if selected {
                    Capsule()
                        .fill((module.tint == .white ? Color.primary : module.tint).opacity(0.16))
                        .overlay(Capsule().strokeBorder((module.tint == .white ? Color.primary : module.tint).opacity(0.18), lineWidth: 1))
                        .matchedGeometryEffect(id: "tab", in: namespace)
                } else if hovering {
                    Capsule().fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(NotchPressStyle())
        .onHover { hovering = $0 }
        .help(module.plainTitle)
        .accessibilityLabel(module.plainTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("notch-tab-" + module.rawValue)
    }
}

/// A Dock widget opened from a dashboard slot, drawn in the notch with a way back.
private struct NotchWidgetDetail: View {
    let widget: DockWidget

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                NotchIconButton(symbol: "chevron.left", label: String(localized: "Back"), size: 24, identifier: "notch-widget-back") {
                    withAnimation(FluenceMotion.resize) { NotchController.shared.openWidgetID = nil }
                }
                Label(widget.title, systemImage: widget.symbol).font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            // Widgets are drawn at their own popup size; taller ones scroll.
            ScrollView(.vertical) {
                widget.detail()
                    .frame(width: min(widget.detailSize.width, 640), height: widget.detailSize.height, alignment: .top)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.05)))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-widget-detail-" + widget.id)
    }
}

/// The navigation: one long, clear Liquid Glass pill floating just under the open notch, its tabs spread evenly along it.
struct NotchNavigationPill: View {
    @Environment(\.notchController) private var injected
    private var controller: NotchController { injected ?? NotchController.shared }
    @Namespace private var tabSelection

    var body: some View {
        HStack(spacing: 0) {
            ForEach(controller.visibleModules) { module in
                NotchTab(module: module, selected: module == controller.module && controller.openWidgetID == nil, namespace: tabSelection) {
                    withAnimation(FluenceMotion.open) { controller.select(module) }
                    if module == .notifications { NotificationHub.shared.markRead() }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 6)
        .frame(width: min(CGFloat(controller.visibleModules.count) * 48 + 76, NotchMetrics.expandedSize.width - 24), height: NotchMetrics.pillHeight)
        .background(Capsule().fill(Color.black.opacity(0.42)))
        .glassEffect(.clear.interactive(), in: Capsule())
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.4), Color.white.opacity(0.1)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(Color.primary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-navigation")
    }
}

/// The middle of a pill's header, where a notch has its camera housing: the time and date, the next event and the weather,
/// so the black band is a glance instead of empty space.
private struct NotchPillGlance: View {
    private let center = NotchActivityCenter.shared
    private let hub = NotchServicesHub.shared
    private let weather = WeatherService.shared
    private let media = NowPlayingService.shared

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(center.clock, format: .dateTime.hour().minute()).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(center.clock, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            }
            if media.isPlaying, let track = media.track {
                divider
                HStack(spacing: 7) {
                    NotchArtwork(size: 24, corner: 5)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(track.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(track.artist).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                    .frame(maxWidth: 130, alignment: .leading)
                }
            } else if let event = hub.todayEvents.first(where: { $0.end > Date() && !$0.isAllDay }) {
                divider
                VStack(alignment: .leading, spacing: 0) {
                    Text(event.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    Text(event.start > Date() ? NotchFormat.relativeShort(to: event.start) : String(localized: "Now"))
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: 150, alignment: .leading)
            }
            if let report = weather.report {
                divider
                HStack(spacing: 5) {
                    Image(systemName: report.condition.symbol(isDay: report.isDay)).symbolRenderingMode(.multicolor)
                    Text(weather.temperature(report.temperature)).font(.system(size: 13, weight: .semibold, design: .rounded))
                }
            }
        }
        .foregroundStyle(.white.opacity(0.92))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-pill-glance")
    }

    private var divider: some View { Divider().frame(height: 22).overlay(Color.white.opacity(0.15)) }
}
