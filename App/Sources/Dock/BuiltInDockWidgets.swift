import AppKit
import FluenceData
import SwiftData
import SwiftUI

/// The widgets that ship with the app. Each is a tile for the bar plus a detail view, drawn with the shared containers.
@MainActor
enum BuiltInDockWidgets {
    static let systemMonitor = DockWidget(
        id: "system-monitor", title: "System Monitor", symbol: "gauge.with.dots.needle.67percent",
        tile: { AnyView(SystemMonitorTile()) },
        detail: { AnyView(SystemMonitorDetail()) },
        detailSize: CGSize(width: 340, height: 380)
    )

    static let storage = DockWidget(
        id: "storage", title: "Storage", symbol: "externaldrive",
        tile: { AnyView(StorageTile()) },
        detail: { AnyView(StorageDetail()) },
        detailSize: CGSize(width: 380, height: 440)
    )

    static let notes = DockWidget(
        id: "notes", title: "Quick Notes", symbol: "note.text",
        tile: { AnyView(DockTileLabel(symbol: "note.text", value: "Notes", caption: "write")) },
        detail: { AnyView(DockNotesDetail()) },
        detailSize: CGSize(width: 420, height: 380)
    )

    static func folder(_ url: URL) -> DockWidget {
        DockWidget(
            id: "folder:" + url.path, title: url.lastPathComponent, symbol: "folder", defaultSide: .right,
            tile: { AnyView(FolderTile(url: url)) },
            detail: { AnyView(FolderDetail(url: url)) },
            detailSize: CGSize(width: 440, height: 420)
        )
    }
}

// MARK: System monitor

private struct SystemMonitorTile: View {
    @State private var stats = SystemStats.shared
    var body: some View {
        DockTileLabel(symbol: "cpu", value: "\(Int(stats.cpu * 100))%",
                      caption: "↓" + DockFormat.rate(stats.downloadRate).replacingOccurrences(of: "/s", with: ""))
            .onAppear { stats.acquire() }
            .onDisappear { stats.release() }
    }
}

private struct SystemMonitorDetail: View {
    @State private var stats = SystemStats.shared

    var body: some View {
        DockPopoverContent(title: "System Monitor", symbol: "gauge.with.dots.needle.67percent") {
            VStack(alignment: .leading, spacing: 14) {
                metric("CPU", "\(Int(stats.cpu * 100))%", history: stats.cpuHistory, maximum: 1, tint: .orange)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Memory").font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(DockFormat.bytes(stats.memoryUsed)) of \(DockFormat.bytes(stats.memoryTotal))")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(stats.memoryUsed / max(stats.memoryTotal, 1), 1)).tint(.purple)
                }
                metric("Download", DockFormat.rate(stats.downloadRate), history: stats.downloadHistory, maximum: nil, tint: .green)
                metric("Upload", DockFormat.rate(stats.uploadRate), history: stats.uploadHistory, maximum: nil, tint: .blue)
            }
            .onAppear { stats.acquire() }
            .onDisappear { stats.release() }
        }
    }

    private func metric(_ title: String, _ value: String, history: [Double], maximum: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(.secondary)
            }
            DockSparkline(values: history, maximum: maximum, tint: tint)
        }
    }
}

// MARK: Storage

private struct StorageTile: View {
    @State private var storage = StorageService.shared
    var body: some View {
        let external = storage.volumes.filter { !$0.isInternal }.count
        DockTileLabel(symbol: "externaldrive", value: "\(storage.volumes.count)",
                      caption: external > 0 ? "\(external) ext" : "vols")
    }
}

private struct StorageDetail: View {
    @State private var storage = StorageService.shared
    @State private var stats = SystemStats.shared

    var body: some View {
        DockPopoverContent(title: "Storage", symbol: "externaldrive") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(storage.volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive.fill")
                                Text(volume.name).font(.subheadline.weight(.medium))
                                Spacer()
                                if volume.isEjectable && !volume.isInternal {
                                    Button("Eject") { storage.eject(volume) }
                                        .buttonStyle(.bordered).controlSize(.small)
                                        .accessibilityIdentifier("dock-eject-" + volume.name)
                                }
                            }
                            ProgressView(value: volume.fraction).tint(volume.fraction > 0.9 ? .red : .accentColor)
                            Text("\(DockFormat.bytes(Double(volume.used))) used · \(DockFormat.bytes(Double(volume.available))) free of \(DockFormat.bytes(Double(volume.total)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !storage.unmounted.isEmpty {
                        Text("Not mounted").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(storage.unmounted) { disk in
                            HStack {
                                Label(disk.name, systemImage: "externaldrive.badge.plus")
                                Spacer()
                                Button("Mount") { storage.mount(disk) }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                    Text("Disk activity").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(stats.drives) { drive in
                        HStack {
                            Text(drive.name).lineLimit(1)
                            Spacer()
                            Text("↓ \(DockFormat.rate(drive.readRate))  ↑ \(DockFormat.rate(drive.writeRate))")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    if let message = storage.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear { stats.acquire(); storage.refresh() }
            .onDisappear { stats.release() }
        }
    }
}

// MARK: Notes

private struct DockNotesDetail: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    @State private var focusToken = 0

    var body: some View {
        DockPopoverContent(title: "Quick Notes", symbol: "note.text") {
            if let note = notes.first {
                NoteEditor(note: note, focusToken: focusToken)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onAppear { focusToken += 1 }
                    .onDisappear { try? context.save() }
            } else {
                Button("Create a Note") {
                    context.insert(Note())
                    try? context.save()
                }
            }
        }
    }
}

// MARK: Folders

private struct FolderTile: View {
    let url: URL
    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().scaledToFit().frame(width: 28, height: 28)
            Text(url.lastPathComponent).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(4)
    }
}

private struct FolderDetail: View {
    let url: URL
    @State private var items: [URL] = []
    @Environment(\.dismissDockPopover) private var dismiss

    var body: some View {
        DockPopoverContent(title: url.lastPathComponent, symbol: "folder") {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                        ForEach(items, id: \.self) { item in
                            Button {
                                NSWorkspace.shared.open(item)
                                dismiss()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                                        .resizable().scaledToFit().frame(width: 44, height: 44)
                                    Text(item.lastPathComponent).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.never)
                if items.isEmpty { Text("This folder is empty").foregroundStyle(.secondary) }
                Button("Open in Finder") {
                    NSWorkspace.shared.open(url)
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        items = contents.sorted {
            let a = (try? $0.resourceValues(forKeys: Set(keys)))?.addedToDirectoryDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: Set(keys)))?.addedToDirectoryDate ?? .distantPast
            return a > b
        }.prefix(40).map { $0 }
    }
}

// MARK: Closing the popover from inside a widget

private struct DismissDockPopoverKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var dismissDockPopover: @MainActor @Sendable () -> Void {
        get { self[DismissDockPopoverKey.self] }
        set { self[DismissDockPopoverKey.self] = newValue }
    }
}
