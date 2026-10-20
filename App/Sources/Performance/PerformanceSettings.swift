import AppKit
import SwiftUI

/// What the app and each of its background features cost right now.
struct PerformanceSettings: View {
    @State private var costs = FeatureCosts.shared
    @State private var memory = FluenceMemory.shared
    @State private var dockController = FluenceDockController.shared
    @State private var quiet = QuietMode.shared
    @AppStorage(InputRouter.enabledKey) private var routerOn = true

    private func mb(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 MB" }
        let mega = Double(bytes) / 1_048_576
        if mega < 1 {
            return String(format: "%.1f MB", mega)
        }
        return String(format: "%.0f MB", mega)
    }

    private func featureRow(_ row: FeatureCosts.Row) -> some View {
        HStack(spacing: 12) {
            Image(systemName: row.feature.symbol).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.feature.title)
                Text(row.isOn ? (row.events > 0 ? "\(rate(row.events)) · \(row.events) in 30 s" : "On, idle") + (row.tapDisables > 0 ? " · input tap was switched off \(row.tapDisables)×" : "") : "Off")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let mem = row.memory, row.isOn {
                Text(mb(mem))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Memory footprint")
            }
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

    private func rate(_ events: Int) -> String {
        let perSecond = Double(events) / 30
        return perSecond >= 10 ? String(format: "%.0f/s", perSecond) : String(format: "%.1f/s", perSecond)
    }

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
                if dockController.isEnabled {
                    LabeledContent("Fluence Dock (RAM)") {
                        Text(costs.dockMemory == 0 ? "…" : mb(costs.dockMemory)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Processor, whole app") {
                    Text(String(format: "%.1f%% of one core", costs.appCPU)).monospacedDigit()
                }
                if dockController.isEnabled {
                    LabeledContent("Fluence Dock (CPU)") {
                        Text(String(format: "%.2f%% of one core", costs.dockCPU)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Right now") } footer: {
                Text("Memory is shared by the whole app; Fluence Dock's memory is calculated from its window surfaces, display layers, and icon caches. The table shows processor time used in the last 30 seconds.")
            }

            Section {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dockController.isEnabled ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(dockController.isEnabled ? "On" : "Off")
                            .foregroundStyle(dockController.isEnabled ? .primary : .secondary)
                    }
                }
                LabeledContent("Memory (RAM)") {
                    Text(dockController.isEnabled ? (costs.dockMemory == 0 ? "…" : mb(costs.dockMemory)) : "—")
                        .monospacedDigit()
                        .foregroundStyle(dockController.isEnabled ? .primary : .secondary)
                }
                LabeledContent("Processor (CPU)") {
                    Text(dockController.isEnabled ? String(format: "%.2f%% of one core", costs.dockCPU) : "—")
                        .monospacedDigit()
                        .foregroundStyle(costs.dockCPU > 2 ? Color.orange : (dockController.isEnabled ? .primary : .secondary))
                }
                HStack {
                    Spacer()
                    Button("Fluence Dock Settings") {
                        SettingsNavigator.shared.request = "fluence-dock"
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                HStack(spacing: 6) {
                    Image(systemName: "dock.arrow.up.rectangle")
                    Text("Fluence Dock")
                }
            } footer: {
                Text("Fluence Dock RAM covers window backing stores across displays, UI surfaces, and cached application icons. Processor shows actual time used in the last 30 seconds.")
            }

            Section {
                Toggle("Quiet mode", isOn: Binding(get: { quiet.manual }, set: { quiet.manual = $0 }))
                Toggle("Quiet automatically in Low Power Mode, and while the screen is locked or asleep",
                       isOn: Binding(get: { quiet.automatic }, set: { quiet.automatic = $0 }))
                if quiet.isQuiet {
                    Label("Quiet now: \(quiet.reason ?? "")", systemImage: "moon.zzz").foregroundStyle(.secondary)
                }
                if let worst = costs.rows.first(where: { $0.isOn && $0.cpu > 0.05 }) {
                    LabeledContent("Busiest feature") {
                        HStack {
                            Text("\(worst.feature.title), \(String(format: "%.2f", worst.cpu))%").foregroundStyle(.secondary)
                            Button("Open its settings") { SettingsNavigator.shared.request = worst.feature.settingsPane }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                Toggle("Shared input router (Hyper key, Finder cut and paste, typing help)", isOn: $routerOn)
                    .accessibilityIdentifier("input-router-toggle")
            } header: { Text("Quiet mode") } footer: {
                Text("Pauses the notch's message, banner and usage checks, the weather, and slows widget refreshes. Everything resumes when quiet mode ends. The input router watches keys on its own thread so typing never waits on the app; turn it off (then reopen Fluence) to give each feature its own tap again.")
            }

            ForEach(costs.groups) { group in
                Section {
                    ForEach(group.rows) { row in featureRow(row) }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: group.group.symbol)
                        Text(group.group.title)
                        Spacer()
                        Text(group.activeCount == 0 ? "All off" : String(format: "%.2f%% of one core", group.cpu))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: "square.stack.3d.up").frame(width: 22).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Everything else")
                        Text("Windows, drawing, the launcher and anything not measured above")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(String(format: "%.2f%%", costs.otherCPU)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .trailing)
                }
                .accessibilityIdentifier("perf-everything-else")
            } footer: {
                Text(String(format: "The groups above used %.2f%% of one core in total; the whole app used %.1f%%. Memory is only shown where it can be measured on its own: the helper process and the Fluence Dock. Everything else shares the app's memory.",
                            costs.featuresCPU, costs.appCPU))
            }
        }
        .formStyle(.settingsPage)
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
