import AppKit
import SwiftUI

/// What the app and each of its background features cost right now.
struct PerformanceSettings: View {
    @State private var costs = FeatureCosts.shared
    @State private var memory = FluenceMemory.shared

    private func mb(_ bytes: UInt64) -> String { String(format: "%.0f MB", Double(bytes) / 1_048_576) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Memory, whole app") {
                    Text(memory.total == 0 ? "…" : mb(memory.total)).monospacedDigit()
                }
                LabeledContent("App itself") { Text(memory.app == 0 ? "…" : mb(memory.app)).monospacedDigit().foregroundStyle(.secondary) }
                LabeledContent("Clipboard helper") {
                    Text(memory.total > memory.app ? mb(memory.total - memory.app) : "—").monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent("Processor, whole app") {
                    Text(String(format: "%.1f%% of one core", costs.appCPU)).monospacedDigit()
                }
            } header: { Text("Right now") } footer: {
                Text("Memory is shared by the whole app, so it can't be split by feature. Idle features cost almost nothing; the table shows how much processor time each one actually used in the last 30 seconds.")
            }

            Section {
                ForEach(costs.rows) { row in
                    HStack(spacing: 12) {
                        Image(systemName: row.feature.symbol).frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.feature.title)
                            Text(row.isOn ? (row.events > 0 ? "\(row.events) events in 30 s" : "On, idle") : "Off")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(row.isOn ? String(format: "%.2f%%", row.cpu) : "—")
                            .monospacedDigit().foregroundStyle(row.cpu > 2 ? Color.orange : .secondary)
                            .frame(width: 64, alignment: .trailing)
                        Button("Settings") {
                            SettingsNavigator.shared.request = row.feature.settingsPane
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Open settings for \(row.feature.title)")
                    }
                    .accessibilityIdentifier("perf-" + row.feature.rawValue)
                }
            } header: { Text("By feature") } footer: {
                Text(String(format: "Together these used %.2f%% of one core. The rest of the app's %.1f%% is windows, drawing and the launcher itself.",
                            costs.featuresCPU, costs.appCPU))
            }
        }
        .formStyle(.grouped)
        .onAppear { costs.start(); memory.start() }
        .onDisappear { costs.stop(); memory.stop() }
    }
}

extension SettingsPane {
    @MainActor static let performance = SettingsPane(
        id: "performance", title: "Performance", symbol: "gauge.with.dots.needle.33percent", tint: .gray,
        group: "About", subtitle: "What the app and each background feature cost right now.",
        content: { AnyView(PerformanceSettings()) }
    )
}
