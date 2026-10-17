import AppKit
import Observation
import SwiftUI

/// What is listening on this Mac right now: every local TCP port with the app behind it, whether it is reachable
/// from the network or only from this Mac, and one click to open it, copy its address or quit the process.
extension BuiltInDockWidgets {
    static let ports = DockWidget(
        id: "ports", title: "Ports", symbol: "point.3.connected.trianglepath.dotted",
        tile: { AnyView(PortsTile()) },
        detail: { AnyView(PortsPopup()) },
        detailSize: CGSize(width: 440, height: 520),
        fittedSize: {
            let rows = PortsModel.shared.ports.count
            return CGSize(width: 440, height: CGFloat(min(max(200 + rows * 52, 260), 560)))
        },
        inline: { AnyView(PortsInline()) },
        inlineWidth: 190
    )
}

struct ListeningPort: Identifiable, Equatable {
    let pid: Int32
    let command: String
    let port: Int
    /// True when the port accepts connections from other devices, not just this Mac.
    let exposed: Bool
    var id: String { "\(pid):\(port)" }
}

@MainActor
@Observable
final class PortsModel {
    static let shared = PortsModel()

    private(set) var ports: [ListeningPort] = []
    private(set) var loaded = false
    @ObservationIgnored private var holders = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func acquire() {
        holders += 1
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                await WidgetPolling.sleep(widget: "ports", fast: 3, slow: 30)
            }
        }
    }

    func release() {
        holders = max(0, holders - 1)
        guard holders == 0 else { return }
        task?.cancel()
        task = nil
    }

    func refresh() async {
        let output = await Task.detached(priority: .utility) { Self.runLsof() }.value
        let parsed = Self.parse(output)
        if parsed != ports { ports = parsed }
        loaded = true
    }

    nonisolated private static func runLsof() -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// `lsof -F` prints one field per line: `p` the process id, `c` its command, `n` each listening address.
    nonisolated static func parse(_ output: String) -> [ListeningPort] {
        var result: [String: ListeningPort] = [:]
        var pid: Int32 = 0
        var command = ""
        for line in output.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value.replacingOccurrences(of: "\\x20", with: " ")
            case "n":
                guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else { continue }
                let host = String(value[..<colon])
                let local = host == "127.0.0.1" || host == "[::1]" || host == "localhost"
                let key = "\(pid):\(port)"
                // The same port is usually listed for IPv4 and IPv6; it is exposed if either one is.
                let exposed = !local || (result[key]?.exposed ?? false)
                result[key] = ListeningPort(pid: pid, command: command, port: port, exposed: exposed)
            default: break
            }
        }
        return result.values.sorted { $0.port != $1.port ? $0.port < $1.port : $0.pid < $1.pid }
    }
}

private struct PortsInline: View {
    @State private var model = PortsModel.shared
    var body: some View {
        let exposed = model.ports.filter(\.exposed).count
        DockInlineLabel(symbol: "point.3.connected.trianglepath.dotted",
                        title: "\(model.ports.count) port\(model.ports.count == 1 ? "" : "s")",
                        detail: exposed > 0 ? "\(exposed) open to network" : "All local",
                        tint: exposed > 0 ? .orange : .primary)
            .onAppear { model.acquire() }
            .onDisappear { model.release() }
    }
}

private struct PortsTile: View {
    @State private var model = PortsModel.shared
    var body: some View {
        DockTileLabel(symbol: "point.3.connected.trianglepath.dotted",
                      caption: model.loaded ? "\(model.ports.count) port\(model.ports.count == 1 ? "" : "s")" : "Ports")
            .onAppear { model.acquire() }
            .onDisappear { model.release() }
    }
}

private struct PortsPopup: View {
    @State private var model = PortsModel.shared
    @State private var confirming: ListeningPort?
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Ports", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                let exposed = model.ports.filter(\.exposed).count
                if exposed > 0 {
                    Text("\(exposed) open to the network")
                        .font(.caption.weight(.medium)).foregroundStyle(.orange)
                        .accessibilityIdentifier("ports-exposed-count")
                }
            }
            if model.ports.isEmpty {
                Text(model.loaded ? "Nothing is listening on a port." : "Looking…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.ports) { port in row(port) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Shows ports opened by your apps and tools. “Network” means other devices can connect.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { model.acquire() }
        .onDisappear { model.release() }
    }

    @ViewBuilder
    private func row(_ port: ListeningPort) -> some View {
        HStack(spacing: 10) {
            Text(String(port.port))
                .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(port.command).lineLimit(1)
                Text(port.exposed ? "Network" : "This Mac only")
                    .font(.caption).foregroundStyle(port.exposed ? Color.orange : Color.secondary)
            }
            Spacer(minLength: 8)
            if confirming?.id == port.id {
                Button("Quit \(port.command)?") { quit(port) }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                    .accessibilityIdentifier("ports-confirm-" + port.id)
                Button("Cancel") { confirming = nil }.controlSize(.small)
            } else {
                iconButton("safari", "Open http://localhost:\(port.port)", id: "ports-open-" + port.id) {
                    if let url = URL(string: "http://localhost:\(port.port)") { WebOpener.open(url) }
                }
                iconButton("doc.on.doc", "Copy http://localhost:\(port.port)", id: "ports-copy-" + port.id) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("http://localhost:\(port.port)", forType: .string)
                    note = "Copied http://localhost:\(port.port)"
                }
                iconButton("xmark.circle", "Quit \(port.command)", id: "ports-quit-" + port.id) { confirming = port }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ports-row-" + port.id)
    }

    private func iconButton(_ symbol: String, _ help: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: 26, height: 26).contentShape(.rect)
        }
        .buttonStyle(DockRowButtonStyle())
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
    }

    private func quit(_ port: ListeningPort) {
        confirming = nil
        if port.pid <= 1 || port.pid == ProcessInfo.processInfo.processIdentifier {
            note = "That process can't be quit from here."
        } else if ProcessActions.protectedNames.contains(port.command) {
            note = "\(port.command) is part of macOS and is left alone."
        } else if kill(port.pid, SIGTERM) == 0 {
            note = "Asked \(port.command) to quit."
            Task { try? await Task.sleep(for: .milliseconds(700)); await model.refresh() }
        } else {
            note = "Not allowed to quit \(port.command)."
        }
    }
}
