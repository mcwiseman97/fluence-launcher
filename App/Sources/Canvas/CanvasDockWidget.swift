import AppKit
import SwiftUI

/// Keeps the dock tile's badge in step with the saved Canvas data (missing work, or the count due today).
@MainActor
enum CanvasWidgetBridge {
    static let badge = DockBadgeState()

    static func update(_ store: CanvasStore) {
        let missing = store.missing.count
        let today = store.todayItems.filter { !$0.assignment.isSubmitted }.count
        if missing > 0 { badge.text = String(min(missing, 99)); badge.tint = .red }
        else if today > 0 { badge.text = String(today); badge.tint = .orange }
        else { badge.text = nil }
    }
}

extension BuiltInDockWidgets {
    @MainActor static let canvas = DockWidget(
        id: "canvas", title: "Canvas", symbol: "graduationcap",
        tile: { AnyView(CanvasDockTile()) },
        detail: { AnyView(CanvasDockPopup()) },
        detailSize: CGSize(width: 380, height: 470),
        inline: { AnyView(CanvasDockInline()) },
        inlineWidth: 210,
        badge: CanvasWidgetBridge.badge
    )
}

private struct CanvasDockTile: View {
    @State private var store = CanvasStore.shared
    var body: some View {
        let next = store.dueSoon().first
        DockTileLabel(symbol: "graduationcap", caption: next.map { CanvasFormat.short($0.due) } ?? "Clear",
                      tint: store.connection == .expired ? .orange : (store.missing.isEmpty ? nil : .red))
            .onAppear { store.refreshIfStale(maxAge: 900); CanvasWidgetBridge.update(store) }
    }
}

private struct CanvasDockInline: View {
    @State private var store = CanvasStore.shared
    var body: some View {
        let next = store.dueSoon().first
        DockInlineLabel(symbol: "graduationcap",
                        title: store.connection == .expired ? "Token expired" : (next?.assignment.title ?? "Nothing due"),
                        detail: next.map { store.shortName($0.courseId) + " · " + CanvasFormat.short($0.due) } ?? (store.missing.isEmpty ? "All caught up" : "\(store.missing.count) missing"))
            .onAppear { store.refreshIfStale(maxAge: 900) }
    }
}

private struct CanvasDockPopup: View {
    @State private var store = CanvasStore.shared

    var body: some View {
        DockPopoverContent(title: "Canvas", symbol: "graduationcap") {
            VStack(alignment: .leading, spacing: 10) {
                if store.connection == .expired {
                    Label("Your token expired. Open Canvas in Fluence to paste a new one.", systemImage: "key.slash").font(.callout).foregroundStyle(.orange)
                } else if !store.isConfigured {
                    Text("Add your Canvas token in Fluence Settings to see your classes here.").font(.callout).foregroundStyle(.secondary)
                } else {
                    let today = store.todayItems
                    let upcoming = store.dueSoon(within: 7)
                    if !store.missing.isEmpty {
                        Label("\(store.missing.count) missing", systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.semibold)).foregroundStyle(.red)
                    }
                    section("Due today", items: today.filter { !$0.assignment.isSubmitted })
                    section("This week", items: upcoming.filter { item in !today.contains(where: { $0.id == item.id }) }.prefix(6).map { $0 })
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(store.visibleCourses.filter { $0.currentScore != nil }) { course in
                                HStack {
                                    Circle().fill(CanvasFormat.color(for: course.id.value)).frame(width: 8, height: 8)
                                    Text(CanvasStore.shortName(course)).font(.callout).lineLimit(1)
                                    Spacer()
                                    Text(CanvasGradeCalc.percentText(course.currentScore)).font(.callout.weight(.semibold)).monospacedDigit()
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Open Canvas") { AppDelegate.shared?.openTool(LauncherTool.canvas.id, immediately: true) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear { store.refreshIfStale(maxAge: 600) }
        }
    }

    @ViewBuilder private func section(_ title: String, items: [CanvasStore.DueItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        Circle().fill(CanvasFormat.color(for: item.courseId)).frame(width: 7, height: 7)
                        Text(item.assignment.title).font(.callout).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(CanvasFormat.short(item.due)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
