import Charts
import SwiftUI

/// Screen time from Focus Ledger, which counts only time at the keyboard and keeps it on this Mac: categories, the
/// most used apps, app switches, and the week.
struct NotchScreenTimeView: View {
    private let usage = NotchController.shared.services.usage
    @State private var day = 0

    private struct AppRow: Identifiable {
        let id: String
        let name: String
        let seconds: Double
        let category: String
    }

    var body: some View {
        let days = usage.notchDays(7)
        let selected = days[safe: days.count - 1 - day]?.day ?? usage.notchToday
        let apps = selected.apps.map { AppRow(id: $0.key, name: $0.value.name, seconds: $0.value.seconds, category: AppCategories.category(for: $0.key)) }
            .sorted { $0.seconds > $1.seconds }
        let categories = Dictionary(grouping: apps, by: \.category).map { (name: $0.key, seconds: $0.value.reduce(0) { $0 + $1.seconds }) }
            .sorted { $0.seconds > $1.seconds }
        HStack(alignment: .top, spacing: 10) {
            NotchCard() {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NotchHeading(day == 0 ? "Today" : "Earlier")
                        Picker("", selection: $day) {
                            ForEach(0..<min(days.count, 7), id: \.self) { offset in
                                Text(offset == 0 ? String(localized: "Today") : offset == 1 ? String(localized: "Yesterday")
                                     : days[days.count - 1 - offset].date.formatted(.dateTime.weekday(.abbreviated))).tag(offset)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                        .accessibilityIdentifier("notch-screentime-day")
                    }
                    HStack(spacing: 14) {
                        ZStack {
                            Chart(categories, id: \.name) { item in
                                SectorMark(angle: .value("Time", item.seconds), innerRadius: .ratio(0.64), angularInset: 1.5)
                                    .foregroundStyle(AppCategories.color(for: item.name))
                                    .cornerRadius(3)
                            }
                            .chartLegend(.hidden)
                            if categories.isEmpty { Circle().stroke(.primary.opacity(0.12), lineWidth: 14).padding(7) }
                            VStack(spacing: 0) {
                                Text(NotchFormat.duration(selected.total)).font(.system(size: 17, weight: .bold, design: .rounded))
                                    .accessibilityIdentifier("notch-screentime-total")
                                Text("active").font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.5))
                            }
                        }
                        .frame(width: 118, height: 118)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(categories.prefix(5), id: \.name) { item in
                                HStack(spacing: 6) {
                                    Circle().fill(AppCategories.color(for: item.name)).frame(width: 7, height: 7)
                                    Text(item.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(NotchFormat.duration(item.seconds)).font(.system(size: 10.5, design: .rounded)).foregroundStyle(.primary.opacity(0.6))
                                }
                            }
                            if categories.isEmpty {
                                Text("Use your Mac for a bit and this fills in.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                            }
                        }
                    }
                    HStack(spacing: 14) {
                        stat(String(localized: "Switches"), "\(selected.switches)", symbol: "arrow.left.arrow.right")
                        stat(String(localized: "Longest stretch"), NotchFormat.duration(selected.longestStreak), symbol: "flame.fill")
                    }
                }
            }
            .frame(width: 330)
            VStack(spacing: 10) {
                NotchCard() {
                    VStack(alignment: .leading, spacing: 5) {
                        NotchHeading("Most Used")
                        let top = apps.first?.seconds ?? 1
                        ForEach(apps.prefix(5)) { app in
                            HStack(spacing: 7) {
                                appIcon(app.id).frame(width: 16, height: 16)
                                Text(app.name).font(.system(size: 11.5)).lineLimit(1).frame(width: 92, alignment: .leading)
                                GeometryReader { proxy in
                                    Capsule().fill(AppCategories.color(for: app.category).gradient)
                                        .frame(width: max(proxy.size.width * app.seconds / max(top, 1), 3))
                                }
                                .frame(height: 6)
                                Text(NotchFormat.duration(app.seconds)).font(.system(size: 10.5, design: .rounded)).foregroundStyle(.primary.opacity(0.6))
                                    .frame(width: 46, alignment: .trailing)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                NotchCard() {
                    Chart(Array(days.enumerated()), id: \.offset) { index, entry in
                        BarMark(x: .value("Day", entry.date.formatted(.dateTime.weekday(.narrow)) + "\(index)"), y: .value("Hours", entry.day.total / 3600))
                            .foregroundStyle(index == days.count - 1 - day ? Color.purple : Color.primary.opacity(0.25))
                            .cornerRadius(3)
                    }
                    .chartXAxis {
                        AxisMarks { value in
                            AxisValueLabel { Text(String((value.as(String.self) ?? "").prefix(1))).font(.system(size: 9)) }
                        }
                    }
                    .chartYAxis(.hidden)
                    .accessibilityLabel(String(localized: "Active time this week"))
                }
                .frame(height: 86)
            }
        }
    }

    private func stat(_ title: String, _ value: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(title).font(.system(size: 9.5)).foregroundStyle(.primary.opacity(0.5))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func appIcon(_ bundleID: String) -> some View {
        Group {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
            } else {
                Image(systemName: "app.fill").resizable().foregroundStyle(.primary.opacity(0.4))
            }
        }
    }
}
