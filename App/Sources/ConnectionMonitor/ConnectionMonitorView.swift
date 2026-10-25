import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let connectionMonitor = LauncherTool(
        id: "connection-monitor", title: "Connection Monitor",
        summary: "See which apps are talking to which servers right now, how much they send, and flag the ones you don't want",
        symbol: "point.3.connected.trianglepath.dotted", tint: .cyan,
        keywords: ["connections", "network", "traffic", "bandwidth", "who is connecting", "nettop", "lsof", "firewall", "little snitch", "outbound", "hostname", "ports", "listening", "internet usage"],
        screen: { dismiss in AnyView(ConnectionMonitorView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(ConnectionMonitorOptions()) }
    )
}

@MainActor
enum ConnectionMonitorWindow {
    private static let window = ToolWindow(
        title: "Connection Monitor", size: NSSize(width: 1120, height: 720), minSize: NSSize(width: 760, height: 440),
        autosaveName: "FluenceConnectionMonitorWindow"
    ) { close in AnyView(ConnectionMonitorView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

struct ConnectionMonitorOptions: View {
    @AppStorage(ConnectionMonitor.resolveKey) private var resolve = true
    @AppStorage(ConnectionMonitor.alertKey) private var alerts = true
    @AppStorage(ConnectionMonitor.intervalKey) private var interval = 2.0
    @State private var store = ConnRuleStore.shared

    var body: some View {
        Section {
            Toggle("Look up hostnames for remote addresses", isOn: $resolve).accessibilityIdentifier("cm-setting-resolve")
            Picker("Refresh every", selection: $interval) {
                Text("1 second").tag(1.0); Text("2 seconds").tag(2.0); Text("5 seconds").tag(5.0)
            }
            .accessibilityIdentifier("cm-setting-interval")
        } header: { Text("Monitoring") } footer: {
            Text("Hostnames come from reverse DNS on each remote address, asked of your Mac's normal DNS server. That reveals the addresses you connect to to whoever runs that DNS server. Turn it off to see addresses only.")
        }
        Section {
            Picker("Flag", selection: $store.mode) {
                Text("Connections that match a block rule").tag(RuleMode.blockList)
                Text("Every internet connection no allow rule covers").tag(RuleMode.allowList)
            }
            .accessibilityIdentifier("cm-setting-mode")
            Toggle("Send a Fluence notification when a connection is flagged", isOn: $alerts).accessibilityIdentifier("cm-setting-alerts")
        } header: { Text("Rules") } footer: {
            Text("Rules are edited in the Connection Monitor window. They only mark and alert: Fluence can't block traffic without a network extension. Use macOS's firewall or a tool built for blocking when you need that.")
        }
        Section("What it can and can't see") {
            Label("It reads what macOS reports for every process: remote address, port, state, bytes and round-trip time. Nothing is captured or stored; the list lives only while the tool is open.", systemImage: "eye")
            Label("It can't see the contents of encrypted traffic, or which website an address was reached for. A hostname may name the cloud or CDN server rather than the site.", systemImage: "lock.shield")
            Label("Traffic through a VPN or proxy shows up as connections to that VPN or proxy.", systemImage: "network.badge.shield.half.filled")
        }
    }
}

// MARK: - Icons

@MainActor
private enum ConnIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ bundlePath: String?) -> NSImage {
        guard let bundlePath else { return NSImage(systemSymbolName: "gearshape.2", accessibilityDescription: nil) ?? NSImage() }
        if let hit = cache[bundlePath] { return hit }
        let image = NSWorkspace.shared.icon(forFile: bundlePath)
        cache[bundlePath] = image
        return image
    }
}

// MARK: - View

struct ConnectionMonitorView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var monitor = ConnectionMonitor.shared
    @State private var rules = ConnRuleStore.shared
    @Environment(LauncherNavigation.self) private var navigation
    @State private var query = ""
    @State private var internetOnly = true
    @State private var activeOnly = false
    @State private var expanded: Set<String> = []
    @State private var selectedApp: String?
    @State private var tab = Tab.connections

    enum Tab: Hashable { case connections, listening, rules }

    var body: some View {
        VStack(spacing: 10) {
            header
            summary
            controls
            if let error = monitor.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(WDStyle.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if embedded { glanceList } else { windowBody }
            if !embedded { footnote }
        }
        .wdRoot()
        .toolbar(.hidden)
        .onAppear { monitor.viewerAppeared() }
        .onDisappear { monitor.viewerDisappeared() }
    }

    // MARK: Header and summary

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Connections").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1)
                    .accessibilityIdentifier("cm-subtitle")
            }
            Spacer(minLength: 6)
            if monitor.violationCount > 0 { WDBadge(text: "\(monitor.violationCount) flagged", tint: WDStyle.danger) }
            if embedded { OpenInWindowButton(title: "Open Monitor", identifier: "cm-open-window") { ConnectionMonitorWindow.show() } }
            else { WDButton(title: "Export CSV", symbol: "square.and.arrow.up", id: "cm-export") { export() } }
            WDIconButton(symbol: monitor.paused ? "play.fill" : "pause.fill", label: monitor.paused ? "Resume" : "Pause") { monitor.togglePause() }
        }
    }

    private var subtitle: String {
        let conns = monitor.apps.reduce(0) { $0 + $1.connections.count }
        if monitor.paused { return "Paused" }
        if monitor.lastUpdate == nil { return "Reading connections…" }
        return "\(wdPlural(monitor.apps.count, "app")) · \(wdPlural(conns, "connection"))"
    }

    private var summary: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Label(ToolFormat.rate(monitor.totalIn), systemImage: "arrow.down").font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(WDStyle.good).monospacedDigit().accessibilityIdentifier("cm-rate-in")
                Label(ToolFormat.rate(monitor.totalOut), systemImage: "arrow.up").font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(WDStyle.accent).monospacedDigit().accessibilityIdentifier("cm-rate-out")
            }
            .frame(width: 130, alignment: .leading)
            Sparkline(points: monitor.history)
                .frame(height: 44)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            WDField(prompt: "Search apps, hosts, addresses, ports", text: $query, identifier: "cm-search")
            Toggle("Internet only", isOn: $internetOnly).toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
                .accessibilityIdentifier("cm-internet-only")
            Toggle("Active only", isOn: $activeOnly).toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
                .accessibilityIdentifier("cm-active-only")
        }
    }

    // MARK: Filtering

    private func visible(_ rows: [ConnRow], app: AppTraffic) -> [ConnRow] {
        rows.filter { row in
            if internetOnly && row.connection.remoteKind != .internet { return false }
            if activeOnly && row.rateIn + row.rateOut < 1 { return false }
            if query.isEmpty { return true }
            return matches(row, app: app)
        }
    }

    private func matches(_ row: ConnRow, app: AppTraffic) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        let c = row.connection
        return app.name.localizedCaseInsensitiveContains(q) || (row.host ?? "").localizedCaseInsensitiveContains(q)
            || c.remote.address.localizedCaseInsensitiveContains(q) || String(c.remote.port ?? -1) == q || c.state.localizedCaseInsensitiveContains(q)
            || String(c.pid) == q || c.proto.localizedCaseInsensitiveContains(q)
    }

    /// Apps that have something to show under the current filters. An app whose name matches shows all its connections.
    private var shownApps: [(app: AppTraffic, rows: [ConnRow])] {
        monitor.apps.compactMap { app in
            let nameHit = !query.isEmpty && app.name.localizedCaseInsensitiveContains(query)
            let rows = nameHit
                ? app.connections.filter { !(internetOnly && $0.connection.remoteKind != .internet) && !(activeOnly && $0.rateIn + $0.rateOut < 1) }
                : visible(app.connections, app: app)
            return rows.isEmpty ? nil : (app, rows)
        }
    }

    // MARK: Launcher glance

    private var glanceList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                let shown = shownApps
                ForEach(shown, id: \.app.id) { entry in
                    let isOpen = expanded.contains(entry.app.id)
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(.smooth(duration: 0.15)) { if isOpen { expanded.remove(entry.app.id) } else { expanded.insert(entry.app.id) } }
                        } label: { appRowLabel(entry.app, count: entry.rows.count, open: isOpen) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("cm-app-" + entry.app.name)
                        if isOpen {
                            VStack(spacing: 0) {
                                ForEach(entry.rows.prefix(10)) { row in connectionLine(row, app: entry.app) }
                                if entry.rows.count > 10 {
                                    Text("\(entry.rows.count - 10) more in the window").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).padding(.vertical, 4)
                                }
                            }
                            .padding(.bottom, 6)
                        }
                    }
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(entry.app.violations > 0 ? WDStyle.danger.opacity(0.5) : WDStyle.cardStroke, lineWidth: 0.75))
                }
                if shown.isEmpty { emptyState }
            }
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
    }

    private var emptyState: some View {
        WDEmpty(symbol: monitor.lastUpdate == nil ? "hourglass" : "network.slash",
                title: monitor.lastUpdate == nil ? "Reading connections…" : "No connections match",
                message: monitor.lastUpdate == nil ? "The first reading takes a moment." : "Try turning off “Internet only” or clearing the search.")
            .frame(height: 220)
    }

    private func appRowLabel(_ app: AppTraffic, count: Int, open: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: ConnIcons.icon(app.bundlePath)).resizable().frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if app.violations > 0 { WDBadge(text: "\(app.violations) flagged", tint: WDStyle.danger) }
                }
                Text("\(wdPlural(count, "connection")) · \(ToolFormat.bytes(app.totalIn + app.totalOut)) this session")
                    .font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text("↓ " + ToolFormat.rate(app.rateIn)).foregroundStyle(app.rateIn >= 1 ? WDStyle.good : WDStyle.tertiary)
                Text("↑ " + ToolFormat.rate(app.rateOut)).foregroundStyle(app.rateOut >= 1 ? WDStyle.accent : WDStyle.tertiary)
            }
            .font(.system(size: 11, design: .rounded).weight(.medium)).monospacedDigit()
            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(width: 12)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func connectionLine(_ row: ConnRow, app: AppTraffic) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.violates ? "exclamationmark.shield.fill" : (row.connection.remoteKind == .internet ? "globe" : "house"))
                .font(.system(size: 11)).foregroundStyle(row.violates ? WDStyle.danger : WDStyle.tertiary).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.host ?? row.connection.remote.address).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text("\(row.connection.remote.text) · \(row.connection.proto.uppercased()) · \(row.connection.state.isEmpty ? "UDP" : row.connection.state)")
                    .font(.system(size: 10)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text("↓ " + ToolFormat.rate(row.rateIn)).font(.system(size: 10.5, design: .rounded)).foregroundStyle(WDStyle.secondary).monospacedDigit()
            Text("↑ " + ToolFormat.rate(row.rateOut)).font(.system(size: 10.5, design: .rounded)).foregroundStyle(WDStyle.secondary).monospacedDigit()
        }
        .padding(.horizontal, 12).padding(.vertical, 3)
        .contextMenu { rowMenu(row, app: app) }
    }

    @ViewBuilder private func rowMenu(_ row: ConnRow, app: AppTraffic) -> some View {
        let target = row.host ?? row.connection.remote.address
        Button("Copy Address") { wdCopy(row.connection.remote.address, navigation, message: "Address copied") }
        if let host = row.host { Button("Copy Hostname") { wdCopy(host, navigation, message: "Hostname copied") } }
        Divider()
        Button("Flag \(app.name) → \(target)") { rules.add(ConnRule(verdict: .block, app: app.name, host: target, port: nil, note: "From a connection")) ; navigation.show("Rule added") }
        Button("Allow \(app.name) → \(target)") { rules.add(ConnRule(verdict: .allow, app: app.name, host: target, port: nil, note: "From a connection")); navigation.show("Rule added") }
    }

    // MARK: Window body

    private var windowBody: some View {
        HStack(alignment: .top, spacing: 10) {
            appSidebar.frame(width: 250)
            VStack(spacing: 8) {
                WDSegmented(options: [(Tab.connections, "Connections"), (.listening, "Listening ports"), (.rules, rules.rules.isEmpty ? "Rules" : "Rules · \(rules.rules.count)")], selection: $tab, identifier: "cm-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch tab {
                case .connections: connectionTable
                case .listening: listeningTable
                case .rules: ConnRulesView(store: rules)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var appSidebar: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                Button { selectedApp = nil } label: {
                    HStack {
                        Image(systemName: "square.grid.2x2").frame(width: 24)
                        Text("All apps").font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selectedApp == nil ? WDStyle.accent.opacity(0.2) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("cm-all-apps")
                Divider().padding(.vertical, 2)
                ForEach(monitor.apps) { app in
                    Button { selectedApp = app.id } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: ConnIcons.icon(app.bundlePath)).resizable().frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(app.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text("↓ \(ToolFormat.rate(app.rateIn))  ↑ \(ToolFormat.rate(app.rateOut))").font(.system(size: 10)).foregroundStyle(WDStyle.secondary).lineLimit(1).monospacedDigit()
                            }
                            Spacer(minLength: 2)
                            if app.violations > 0 { Circle().fill(WDStyle.danger).frame(width: 7, height: 7) }
                            Text("\(app.connections.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selectedApp == app.id ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cm-app-" + app.name)
                }
            }
            .padding(3)
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var tableRows: [(app: AppTraffic, row: ConnRow)] {
        shownApps.filter { selectedApp == nil || $0.app.id == selectedApp }.flatMap { entry in entry.rows.map { (entry.app, $0) } }
            .sorted { ($0.row.rateIn + $0.row.rateOut) > ($1.row.rateIn + $1.row.rateOut) }
    }

    private var connectionTable: some View {
        let rows = tableRows
        return ScrollView {
            LazyVStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("APP").frame(width: 130, alignment: .leading)
                    Text("HOST · ADDRESS").frame(maxWidth: .infinity, alignment: .leading)
                    Text("STATE").frame(width: 84, alignment: .leading)
                    Text("↓ RATE").frame(width: 78, alignment: .trailing)
                    Text("↑ RATE").frame(width: 78, alignment: .trailing)
                    Text("TOTAL").frame(width: 92, alignment: .trailing)
                    Text("RTT").frame(width: 56, alignment: .trailing)
                }
                .font(.system(size: 10, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                ForEach(rows, id: \.row.id) { entry in tableRow(entry.row, app: entry.app) }
                if rows.isEmpty { emptyState }
            }
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("cm-table")
    }

    private func tableRow(_ row: ConnRow, app: AppTraffic) -> some View {
        let c = row.connection
        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(nsImage: ConnIcons.icon(app.bundlePath)).resizable().frame(width: 16, height: 16)
                Text(app.name).lineLimit(1)
            }
            .frame(width: 130, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(row.host ?? c.remote.address).lineLimit(1).truncationMode(.middle)
                    switch row.verdict {
                    case .violation(let why): WDBadge(text: "flagged", tint: WDStyle.danger).help(why)
                    case .allowed(let why): WDBadge(text: "allowed", tint: WDStyle.good).help(why)
                    case .none: EmptyView()
                    }
                }
                Text("\(c.remote.text) · \(c.proto.uppercased()) · \(c.interface)").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(c.state.isEmpty ? "UDP" : c.state).foregroundStyle(WDStyle.secondary).frame(width: 84, alignment: .leading).lineLimit(1)
            Text(ToolFormat.rate(row.rateIn)).foregroundStyle(row.rateIn >= 1 ? WDStyle.good : WDStyle.tertiary).frame(width: 78, alignment: .trailing)
            Text(ToolFormat.rate(row.rateOut)).foregroundStyle(row.rateOut >= 1 ? WDStyle.accent : WDStyle.tertiary).frame(width: 78, alignment: .trailing)
            Text(ToolFormat.bytes(c.bytesIn + c.bytesOut)).foregroundStyle(WDStyle.secondary).frame(width: 92, alignment: .trailing)
            Text(c.rttMs.map { String(format: "%.0f ms", $0) } ?? "–").foregroundStyle(WDStyle.secondary).frame(width: 56, alignment: .trailing)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(row.violates ? WDStyle.danger.opacity(0.08) : Color.clear)
        .contextMenu { rowMenu(row, app: app) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cm-conn-" + c.id)
    }

    private var listeningTable: some View {
        let entries = monitor.apps.filter { selectedApp == nil || $0.id == selectedApp }.flatMap { app in
            app.listening.filter { row in
                query.isEmpty || app.name.localizedCaseInsensitiveContains(query) || String(row.connection.local.port ?? -1) == query
            }.map { (app, $0) }
        }
        let exposed = { (row: ConnRow) in !row.connection.local.address.hasPrefix("127.") && row.connection.local.address != "::1" }
        return ScrollView {
            LazyVStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("APP").frame(width: 160, alignment: .leading)
                    Text("PORT").frame(width: 70, alignment: .leading)
                    Text("PROTOCOL").frame(width: 80, alignment: .leading)
                    Text("REACHABLE FROM").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 10, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary).padding(.horizontal, 10).padding(.vertical, 6)
                ForEach(entries, id: \.1.id) { app, row in
                    HStack(spacing: 8) {
                        Text(app.name).lineLimit(1).frame(width: 160, alignment: .leading)
                        Text(row.connection.local.port.map(String.init) ?? "–").frame(width: 70, alignment: .leading).monospacedDigit()
                        Text(row.connection.proto.uppercased()).frame(width: 80, alignment: .leading).foregroundStyle(WDStyle.secondary)
                        HStack(spacing: 5) {
                            if exposed(row) { WDBadge(text: "other devices", tint: WDStyle.warn); Text(row.connection.local.isWildcard ? "all interfaces" : row.connection.local.address).foregroundStyle(WDStyle.secondary) }
                            else { WDBadge(text: "this Mac only", tint: WDStyle.good) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 4)
                }
                if entries.isEmpty { WDEmpty(symbol: "ear", title: "Nothing is listening", message: "No app has an open port matching the search.").frame(height: 200) }
            }
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var footnote: some View {
        Text("Hostnames are reverse-DNS names for the server's address, so they can name a cloud or CDN host rather than the site. Rules mark and alert but can't block traffic; that needs a network extension.")
            .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "connections.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try monitor.csv().write(to: url, atomically: true, encoding: .utf8); navigation.show("Exported") }
        catch { navigation.show("Could not save: \(error.localizedDescription)") }
    }
}

// MARK: - Sparkline

private struct Sparkline: View {
    let points: [RatePoint]
    var body: some View {
        Canvas { context, size in
            guard points.count > 1 else {
                context.draw(Text("Collecting…").font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let peak = max(points.map { max($0.rateIn, $0.rateOut) }.max() ?? 1, 1024)
            func path(_ value: (RatePoint) -> Double) -> Path {
                var p = Path()
                for (i, point) in points.enumerated() {
                    let x = size.width * CGFloat(i) / CGFloat(max(points.count - 1, 1))
                    let y = size.height - size.height * CGFloat(value(point) / peak) * 0.92 - 1
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                return p
            }
            var fill = path { $0.rateIn }
            fill.addLine(to: CGPoint(x: size.width, y: size.height)); fill.addLine(to: CGPoint(x: 0, y: size.height)); fill.closeSubpath()
            context.fill(fill, with: .color(WDStyle.good.opacity(0.14)))
            context.stroke(path { $0.rateIn }, with: .color(WDStyle.good), lineWidth: 1.6)
            context.stroke(path { $0.rateOut }, with: .color(WDStyle.accent), lineWidth: 1.6)
        }
        .overlay(alignment: .topTrailing) {
            Text("peak " + ToolFormat.rate(max(points.map { max($0.rateIn, $0.rateOut) }.max() ?? 0, 0))).font(.system(size: 9.5)).foregroundStyle(WDStyle.tertiary)
        }
        .accessibilityLabel("Traffic over the last few minutes")
    }
}

// MARK: - Rules

struct ConnRulesView: View {
    @Bindable var store: ConnRuleStore

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(WDStyle.accent)
                Text("Rules mark connections and send an alert. They can't stop traffic: Fluence has no network extension, so use your firewall to actually block something.")
                    .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(WDStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                WDSegmented(options: [(RuleMode.blockList, "Flag blocked only"), (.allowList, "Flag everything not allowed")], selection: $store.mode, identifier: "cm-rule-mode")
                Spacer()
                WDButton(title: "Add Rule", symbol: "plus", prominent: true, id: "cm-add-rule") { store.add(ConnRule()) }
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($store.rules) { $rule in
                        HStack(spacing: 8) {
                            Toggle("", isOn: $rule.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            Picker("", selection: $rule.verdict) {
                                Text("Block").tag(ConnRule.Verdict.block); Text("Allow").tag(ConnRule.Verdict.allow)
                            }
                            .labelsHidden().frame(width: 86)
                            WDField(prompt: "App (any)", text: $rule.app, identifier: "cm-rule-app").frame(width: 130)
                            WDField(prompt: "Host or address, * allowed", text: $rule.host, mono: true, identifier: "cm-rule-host")
                            WDField(prompt: "Port", text: Binding(get: { rule.port.map(String.init) ?? "" }, set: { rule.port = Int($0) }), identifier: "cm-rule-port").frame(width: 70)
                            WDIconButton(symbol: "trash", label: "Delete rule", tint: WDStyle.danger) { store.remove(rule.id) }
                        }
                        .padding(8)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .opacity(rule.enabled ? 1 : 0.55)
                        if rule.isEmptyMatcher {
                            Text("This rule has no app, host or port, so it matches nothing. Fill in at least one.").font(.system(size: 11)).foregroundStyle(WDStyle.warn)
                        }
                    }
                    if store.rules.isEmpty {
                        WDEmpty(symbol: "shield.lefthalf.filled", title: "No rules yet",
                                message: "Add a rule, or right-click a connection and choose Flag or Allow. The first matching rule wins.").frame(height: 220)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}
