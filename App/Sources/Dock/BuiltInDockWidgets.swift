import AppKit
import FluenceData
import SwiftData
import SwiftUI

/// The widgets that ship with the app. Each is a tile for the bar plus a detail view, drawn with the shared containers.
@MainActor
enum BuiltInDockWidgets {
    static func folder(_ url: URL) -> DockWidget {
        DockWidget(
            id: "folder:" + url.path, title: url.lastPathComponent, symbol: "folder", defaultSide: .right,
            tile: { AnyView(FolderTile(url: url)) },
            detail: { AnyView(FolderDetail(url: url)) },
            detailSize: CGSize(width: 440, height: 520),
            fittedSize: {
                let count = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                          options: [.skipsHiddenFiles]))?.count ?? 0
                let rows = max(1, Int((Double(min(count, 40)) / 4).rounded(.up)))
                // Title and button take about 120 points; each row of icons about 80.
                return CGSize(width: 440, height: CGFloat(140 + rows * 80))
            },
            inline: { AnyView(FolderInline(url: url)) },
            inlineWidth: 190
        )
    }
}

// MARK: Folders

private struct FolderInline: View {
    let url: URL
    var body: some View {
        let count = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles]))?.count ?? 0
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(count) item\(count == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }
}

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
