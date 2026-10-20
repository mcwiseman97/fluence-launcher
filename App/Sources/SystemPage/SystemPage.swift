import AppKit
import SwiftUI

/// The menu bar panel's System page: how the Mac is doing, what is using it, and a way to stop the culprits.
struct SystemTab: View {
    @State private var model = SystemHealthModel.shared
    /// Memory is what the page opens on; the last choice is remembered.
    @AppStorage("systemPageSort") private var sort = SystemHealthModel.Sort.memory
    @State private var expanded: String?
    @State private var confirmingForce: String?
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                healthCard
                vitals
                appsSection
                checksSection
            }
            .padding(.bottom, 4)
        }
        .scrollIndicators(.hidden)
        .onAppear { model.acquire() }
        .onDisappear { model.release() }
    }

    // MARK: Health summary

    /// One compact line: how the Mac is doing. The health checks below carry the detail.
    private var healthCard: some View {
        let level = model.overall
        let color = color(for: level)
        let headline = model.loaded ? model.headline : "Checking your Mac…"
        let summary = model.loaded ? model.summary : "Reading processes, memory and disk."
        return HStack(spacing: 10) {
            ZStack {
                Circle().fill(color.opacity(0.2))
                Image(systemName: level == .good ? "checkmark" : (level == .watch ? "eye" : "exclamationmark"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color)
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            (Text(headline).font(.system(size: 13, weight: .semibold))
                + Text("  ") + Text(summary).font(.system(size: 11)).foregroundColor(.secondary))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 1))
        .help(headline + ". " + summary)
        .animation(.easeOut(duration: 0.25), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headline + ". " + summary)
        .accessibilityIdentifier("system-headline")
    }

    // MARK: Vitals

    private var vitals: some View {
        let stats = model.stats
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            vital("CPU", value: "\(DockFormat.percent(stats.cpu))%", detail: "\(model.cores) cores",
                  history: stats.cpuHistory, maximum: 1, tint: tint(for: stats.cpu, warn: 0.7, bad: 0.9))
            vital("Memory", value: "\(DockFormat.percent(stats.memoryUsed / max(stats.memoryTotal, 1)))%",
                  detail: "\(SystemHealthModel.bytes(UInt64(max(stats.memoryUsed, 0)))) of \(SystemHealthModel.bytes(UInt64(stats.memoryTotal)))",
                  history: model.memoryHistory, maximum: 1,
                  tint: model.pressure >= 4 ? .red : (model.pressure == 2 ? .orange : .green))
            vital("Network", value: "↓ " + DockFormat.rate(stats.downloadRate), detail: "↑ " + DockFormat.rate(stats.uploadRate),
                  history: stats.downloadHistory, maximum: nil, tint: .blue)
            vital("Disk", value: model.diskTotal == 0 ? "–" : SystemHealthModel.bytes(model.diskFree) + " free",
                  detail: model.swapUsed > 0 ? "\(SystemHealthModel.bytes(model.swapUsed)) swap" : "No swap in use",
                  history: [], maximum: nil, tint: .teal,
                  fill: model.diskTotal == 0 ? nil : 1 - Double(model.diskFree) / Double(model.diskTotal))
        }
    }

    private func vital(_ title: String, value: String, detail: String, history: [Double], maximum: Double?, tint: Color,
                       fill: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            if let fill {
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.10))
                        .overlay(alignment: .leading) {
                            Capsule().fill(fill > 0.9 ? Color.red : (fill > 0.8 ? Color.orange : tint))
                                .frame(width: max(4, proxy.size.width * min(max(fill, 0), 1)))
                        }
                }
                .frame(height: 6)
            } else {
                DockSparkline(values: history, maximum: maximum, tint: tint)
                    .frame(height: 14)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("system-vital-" + title.lowercased())
    }

    // MARK: Top apps

    private var appsSection: some View {
        let list = Array(model.sorted(by: sort).prefix(8))
        let top = max(sort == .cpu ? (list.first?.cpu ?? 1) : Double(list.first?.footprint ?? 1), 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("USING THE MOST").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Picker("Sort", selection: $sort) {
                    ForEach(SystemHealthModel.Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                .accessibilityIdentifier("system-sort")
            }
            VStack(spacing: 0) {
                if list.isEmpty {
                    Text(model.loaded ? "Nothing is using much right now." : "Looking…")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 22)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { Divider().opacity(0.18).padding(.leading, 46) }
                    row(app, top: top)
                }
            }
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }

    private func row(_ app: AppUsage, top: Double) -> some View {
        let value = sort == .cpu ? app.cpu : Double(app.footprint)
        let isOpen = expanded == app.id
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { expanded = isOpen ? nil : app.id }
                confirmingForce = nil
                message = nil
            } label: {
                HStack(spacing: 10) {
                    icon(for: app).frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(app.name).lineLimit(1).font(.system(size: 13, weight: .medium))
                            if app.concern != .none {
                                Circle().fill(app.concern == .trouble ? Color.red : Color.orange).frame(width: 7, height: 7)
                            }
                            Spacer(minLength: 6)
                            Text(sort == .cpu ? "\(Int(app.cpu.rounded()))%" : SystemHealthModel.bytes(app.footprint))
                                .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                            Text(sort == .cpu ? SystemHealthModel.bytes(app.footprint) : "\(Int(app.cpu.rounded()))%")
                                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                        }
                        GeometryReader { proxy in
                            Capsule().fill(.white.opacity(0.08))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(barColor(app))
                                        .frame(width: max(3, proxy.size.width * min(value / top, 1)))
                                }
                        }
                        .frame(height: 4)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("system-app-" + app.id)

            if isOpen { details(app).transition(.opacity) }
        }
    }

    private func details(_ app: AppUsage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reason = app.reason {
                Label(reason, systemImage: app.concern == .trouble ? "exclamationmark.triangle.fill" : "eye.fill")
                    .font(.system(size: 11)).foregroundStyle(app.concern == .trouble ? Color.red : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(app.processCount) process\(app.processCount == 1 ? "" : "es") · \(app.cores(coreCount: model.cores)) · pid \(String(app.leadPID))")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if app.processCount > 1 { breakdown(app) }
            if confirmingForce == app.id {
                HStack(spacing: 8) {
                    Text("Force quit \(app.name)? Unsaved work will be lost.").font(.system(size: 11))
                    Spacer()
                    pill("Cancel", id: "system-force-cancel") { confirmingForce = nil }
                    pill("Force Quit", destructive: true, id: "system-force-confirm") {
                        message = model.quit(app, force: true)
                        confirmingForce = nil
                        expanded = nil
                    }
                }
            } else {
                HStack(spacing: 8) {
                    pill("Quit", id: "system-quit") {
                        message = model.quit(app, force: false)
                        if message == nil { expanded = nil }
                    }
                    .disabled(!app.canQuit)
                    pill("Force Quit", destructive: true, id: "system-force") { confirmingForce = app.id }
                        .disabled(!app.canQuit)
                    if !app.canQuit {
                        Text("System process").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10).padding(.leading, 36)
    }

    /// What the app's totals are made of: each kind of process it runs, biggest first.
    private func breakdown(_ app: AppUsage) -> some View {
        let sorted = app.parts.sorted { sort == .cpu ? $0.cpu > $1.cpu : $0.footprint > $1.footprint }
        let shown = sorted.prefix(6)
        let rest = sorted.dropFirst(6)
        return VStack(spacing: 4) {
            ForEach(shown) { part in
                breakdownLine(part.count > 1 ? "\(part.name) × \(part.count)" : part.name, cpu: part.cpu, footprint: part.footprint)
            }
            if !rest.isEmpty {
                breakdownLine("\(rest.reduce(0) { $0 + $1.count }) more", cpu: rest.reduce(0) { $0 + $1.cpu },
                              footprint: rest.reduce(0) { $0 + $1.footprint })
            }
        }
        .accessibilityIdentifier("system-breakdown")
    }

    private func breakdownLine(_ name: String, cpu: Double, footprint: UInt64) -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(sort == .cpu ? "\(Int(cpu.rounded()))%" : SystemHealthModel.bytes(footprint)).monospacedDigit()
            Text(sort == .cpu ? SystemHealthModel.bytes(footprint) : "\(Int(cpu.rounded()))%")
                .foregroundStyle(.tertiary).monospacedDigit().frame(width: 58, alignment: .trailing)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func pill(_ title: String, destructive: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(destructive ? Color.red.opacity(0.75) : Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: Checks

    private var checksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("HEALTH CHECKS").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(model.checks.enumerated()), id: \.element.id) { index, check in
                    if index > 0 { Divider().opacity(0.18).padding(.leading, 40) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: check.symbol)
                            .font(.system(size: 13)).foregroundStyle(color(for: check.level)).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title).font(.system(size: 12, weight: .medium))
                            Text(check.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("system-check-" + check.id)
                }
            }
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: Helpers

    private func icon(for app: AppUsage) -> some View {
        Group {
            if let bundle = app.bundlePath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: bundle)).resizable()
            } else {
                Image(systemName: "terminal").resizable().scaledToFit().padding(4).foregroundStyle(.secondary)
            }
        }
    }

    private func color(for level: HealthCheck.Level) -> Color {
        switch level {
        case .good: .green
        case .watch: .orange
        case .critical: .red
        }
    }

    private func tint(for fraction: Double, warn: Double, bad: Double) -> Color {
        fraction >= bad ? .red : (fraction >= warn ? .orange : .green)
    }

    private func barColor(_ app: AppUsage) -> Color {
        switch app.concern {
        case .trouble: .red
        case .watch: .orange
        case .none: Color.accentColor
        }
    }
}

private extension AppUsage {
    /// "1.2 cores" style description of CPU use.
    func cores(coreCount: Int) -> String {
        String(format: "%.1f core%@", cpu / 100, abs(cpu / 100 - 1) < 0.05 ? "" : "s")
    }
}
