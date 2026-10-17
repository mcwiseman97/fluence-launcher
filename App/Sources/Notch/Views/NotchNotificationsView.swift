import SwiftUI

/// Notifications gathered in the notch: scan them, open one, clear them, and reply while the banner is still up.
struct NotchNotificationsView: View {
    private let hub = NotificationHub.shared
    private let prefs = NotchPreferences.shared
    @State private var replyingTo: String?
    @State private var replyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NotchHeading("Recent")
                Spacer()
                if let status = hub.replyStatus {
                    Text(status).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                }
                if !hub.items.isEmpty {
                    NotchPillButton(title: String(localized: "Clear All"), symbol: "xmark", tint: .primary, identifier: "notch-notifications-clear-all") {
                        withAnimation(.smooth) { hub.clearAll() }
                    }
                }
            }
            if !prefs.data.captureSystemNotifications {
                NotchEmptyState(symbol: "bell.slash", title: "Notifications are off",
                                message: "Turn them on to gather the alerts macOS shows into the notch.",
                                actionTitle: String(localized: "Turn On")) { prefs.data.captureSystemNotifications = true }
            } else if hub.needsAccessibility {
                NotchEmptyState(symbol: "hand.raised", title: "Fluence needs Accessibility",
                                message: "Notifications are read from the banners macOS shows, which takes the Accessibility permission.",
                                actionTitle: String(localized: "Open Accessibility Settings")) {
                    WindowManager.requestAccess()
                    WindowManager.openAccessibilitySettings()
                }
            } else if hub.items.isEmpty {
                NotchEmptyState(symbol: "bell", title: "All caught up",
                                message: "New notifications collect here while Fluence is running. They're kept in memory only.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(hub.items) { item in row(item) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.horizontal, 4)
        .onAppear { hub.markRead() }
    }

    private func row(_ item: NotchNotification) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if let icon = hub.appIcon(for: item) {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: item.symbol ?? "app.badge").resizable().scaledToFit().padding(5).foregroundStyle(.blue)
                    }
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.app).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.55))
                        if item.isLive { Circle().fill(.green).frame(width: 5, height: 5).help(String(localized: "Still on screen")) }
                        Spacer()
                        Text(item.date, format: .relative(presentation: .named)).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.4))
                    }
                    if !item.title.isEmpty { Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1) }
                    if !item.subtitle.isEmpty { Text(item.subtitle).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
                    if !item.body.isEmpty { Text(item.body).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.75)).lineLimit(2) }
                }
                VStack(spacing: 4) {
                    NotchIconButton(symbol: "xmark", label: String(localized: "Clear"), size: 22, identifier: "notch-notification-clear-" + item.title) {
                        withAnimation(.smooth) { hub.clear(item) }
                    }
                    NotchIconButton(symbol: "arrow.up.forward", label: String(localized: "Open"), size: 22, identifier: "notch-notification-open-" + item.title) {
                        hub.open(item)
                        NotchController.shared.collapse()
                    }
                }
            }
            if item.canReply {
                if replyingTo == item.id {
                    HStack(spacing: 6) {
                        NotchTextField(prompt: String(localized: "Reply to \(item.app)"), text: $replyText, identifier: "notch-notification-reply-field") { send(item) }
                        NotchPillButton(title: String(localized: "Send"), symbol: "paperplane.fill", tint: .blue, prominent: true, identifier: "notch-notification-send") { send(item) }
                    }
                } else {
                    NotchPillButton(title: String(localized: "Reply"), symbol: "arrowshape.turn.up.left.fill", tint: .blue, identifier: "notch-notification-reply") {
                        replyingTo = item.id
                        replyText = ""
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.07)))
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-notification-" + item.title)
    }

    private func send(_ item: NotchNotification) {
        let text = replyText
        Task {
            if await hub.reply(to: item, text: text) { replyingTo = nil; replyText = "" }
        }
    }
}
