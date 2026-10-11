import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A shelf for the file you are carrying from one place to another: drop it on the tile (or in the popup), go to
/// the app that needs it, and drag it back out. The shelf keeps references, never copies, and forgets files that
/// have since been moved or deleted.
extension BuiltInDockWidgets {
    static let shelf = DockWidget(
        id: "shelf", title: "Shelf", symbol: "tray.and.arrow.down",
        tile: { AnyView(ShelfTile()) },
        detail: { AnyView(ShelfPopup()) },
        detailSize: CGSize(width: 440, height: 440),
        fittedSize: {
            let rows = max(1, Int((Double(min(ShelfModel.shared.items.count, 24)) / 4).rounded(.up)))
            return CGSize(width: 440, height: CGFloat(150 + rows * 104))
        }
    )
}

struct ShelfItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var added = Date()
    var url: URL { URL(fileURLWithPath: path) }
}

@MainActor
@Observable
final class ShelfModel {
    static let shared = ShelfModel()
    static let limit = 60

    private(set) var items: [ShelfItem] = []

    private init() {
        items = DockWidgetStore.load([ShelfItem].self, widget: "shelf", file: "items.json") ?? []
        prune()
    }

    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path), !items.contains(where: { $0.path == path }) else { continue }
            items.insert(ShelfItem(path: path), at: 0)
        }
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    /// Forgets files that no longer exist.
    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept.count != items.count { items = kept; save() }
    }

    private func save() { DockWidgetStore.save(items, widget: "shelf", file: "items.json") }

    /// Reads file URLs out of a drop, however many items were dragged.
    func accept(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        for provider in wanted {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let found = item as? URL { url = found }
                guard let url else { return }
                Task { @MainActor in ShelfModel.shared.add([url]) }
            }
        }
        return true
    }
}

private struct ShelfTile: View {
    @State private var model = ShelfModel.shared
    @State private var targeted = false

    var body: some View {
        DockTileLabel(symbol: targeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down",
                      value: model.items.isEmpty ? "Shelf" : "\(model.items.count)",
                      caption: targeted ? "drop" : (model.items.isEmpty ? "drop" : "files"),
                      tint: targeted ? .accentColor : .primary)
            .contentShape(.rect)
            .onDrop(of: [.fileURL], isTargeted: $targeted) { model.accept($0) }
    }
}

private struct ShelfPopup: View {
    @State private var model = ShelfModel.shared
    @State private var targeted = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Shelf", systemImage: "tray.and.arrow.down").font(.headline)
                Spacer()
                if !model.items.isEmpty {
                    Button("Clear") { model.clear() }
                        .controlSize(.small)
                        .accessibilityIdentifier("shelf-clear")
                }
            }
            if model.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("Drop files here").font(.subheadline.weight(.medium))
                    Text("Then drag them out into any app or folder.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(model.items) { item in cell(item) }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .padding(6)
                .allowsHitTesting(false)
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { model.accept($0) }
        .onAppear { model.prune() }
    }

    private func cell(_ item: ShelfItem) -> some View {
        let url = item.url
        return VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 40, height: 40)
            Text(url.lastPathComponent)
                .font(.caption).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8).padding(.horizontal, 4)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onDrag { NSItemProvider(object: url as NSURL) }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .help(url.path)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Divider()
            Button("Remove from Shelf") { model.remove(item.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityIdentifier("shelf-item-" + item.id.uuidString)
        .accessibilityAction(named: "Remove from Shelf") { model.remove(item.id) }
    }
}
