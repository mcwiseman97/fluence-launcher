import SwiftUI

/// Canvas in the notch: the next deadline with a countdown, what is due next, and what is missing or unread. It reads
/// the saved Canvas data only; its one tick (a minute) runs only while this page is on screen.
struct NotchCanvasView: View {
    private let store = CanvasStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(now: context.date)
        }
        .task {
            store.loadIfNeeded()
            CanvasNotchSummary.acknowledge()
        }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        if store.connection == .notConfigured {
            message(symbol: "graduationcap", title: "Connect Canvas", detail: "Add your access token in the Canvas tool to see your deadlines here.", action: "Open Canvas") { CanvasWindow.show() }
        } else if store.connection == .expired {
            message(symbol: "key.slash", title: "Canvas token expired", detail: "Paste a new access token in the Canvas tool.", action: "Open Canvas") { CanvasWindow.show() }
        } else {
            let items = store.dueSoon(within: 14)
            let today = Calendar.current
            VStack(alignment: .leading, spacing: 10) {
                header(items.first, now: now)
                if items.isEmpty {
                    Text("Nothing due in the next two weeks.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.55)).padding(.top, 4)
                }
                VStack(spacing: 3) {
                    ForEach(items.prefix(4)) { item in
                        Button {
                            store.pendingRoute = .assignment(item.courseId, item.assignment.id.value)
                            CanvasWindow.show()
                        } label: {
                            HStack(spacing: 8) {
                                Circle().fill(CanvasFormat.color(for: item.courseId)).frame(width: 8, height: 8)
                                Text(item.assignment.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text(store.shortName(item.courseId)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(today.isDateInToday(item.due) ? "Today " + item.due.formatted(date: .omitted, time: .shortened) : CanvasFormat.due(item.due))
                                    .font(.system(size: 11, weight: .medium)).foregroundStyle(today.isDateInToday(item.due) ? Color.orange : .primary.opacity(0.6)).lineLimit(1)
                            }
                            .padding(.horizontal, 8).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.06)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("notch-canvas-item-\(item.id)")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func header(_ next: CanvasStore.DueItem?, now: Date) -> some View {
        let missing = store.missing.count
        let unread = store.unreadMessages + store.unreadAnnouncements.count
        let todayCount = store.todayItems.filter { !$0.assignment.isSubmitted }.count
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let next {
                Text(compact(next.due.timeIntervalSince(now))).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(CanvasFormat.color(for: next.courseId)).accessibilityIdentifier("notch-canvas-countdown")
                VStack(alignment: .leading, spacing: 1) {
                    Text(next.assignment.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("until due · " + store.shortName(next.courseId)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                }
            } else {
                Text("All clear").font(.system(size: 22, weight: .bold, design: .rounded))
            }
            Spacer()
            chip("\(todayCount)", symbol: "sun.max.fill", tint: .orange)
            chip("\(missing)", symbol: "exclamationmark.triangle.fill", tint: missing > 0 ? .red : .gray)
            chip("\(unread)", symbol: "tray.fill", tint: unread > 0 ? .blue : .gray)
        }
    }

    private func chip(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 8).frame(height: 22).background(Capsule().fill(tint.opacity(0.14)))
    }

    /// "2d 4h", "3h 20m", "12m".
    private func compact(_ seconds: TimeInterval) -> String {
        let minutes = max(Int(seconds / 60), 0)
        if minutes >= 2880 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    private func message(symbol: String, title: String, detail: String, action: String, run: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.orange)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.6)).multilineTextAlignment(.center)
            Button(action: run) { Text(action).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 26).background(Capsule().fill(.orange.opacity(0.85))) }
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
