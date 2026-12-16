import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Gets dropped files onto the one Shelf (`ShelfModel`) from anywhere that accepts drops.
@MainActor
enum ShelfDrop {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
        var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    }

    static func accept(_ providers: [NSItemProvider], toFolderRules: Bool = false) {
        let box = Box()
        let group = DispatchGroup()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                let urls = box.all
                guard !urls.isEmpty else { return }
                if toFolderRules { FRSendToRules.choose(urls); return }
                ShelfModel.shared.add(urls)
                NotchActivityCenter.shared.flash(symbol: "tray.and.arrow.down.fill", text: String(localized: "Shelf: \(urls.count)"), tint: .blue)
            }
        }
    }
}

/// The Shelf in the launcher: its files, and every file action the Dock widget has.
struct ShelfScreen: View {
    let dismiss: () -> Void
    private let shelf = ShelfModel.shared
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ItemListScreen(prompt: "Files on your Shelf", empty: "The Shelf is empty. Drop files on the notch, shake a dragged file, or add from Finder.",
                       leading: "↩ reveals in Finder", refresh: .seconds(1)) { query in
            shelf.prune()
            let items = shelf.items
            var rows: [ToolItem] = []
            if let status = shelf.status {
                rows.append(ToolItem(id: "status", title: status, subtitle: nil, icon: .symbol(shelf.statusIsProblem ? "exclamationmark.triangle" : "checkmark.circle")) {})
            }
            let needle = query.trimmingCharacters(in: .whitespaces)
            for item in items where needle.isEmpty || item.url.lastPathComponent.localizedCaseInsensitiveContains(needle) {
                rows.append(ToolItem(id: item.id.uuidString, title: item.url.lastPathComponent,
                                     subtitle: item.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                                     icon: .image(FileIconCache.icon(for: item.url))) {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                })
            }
            guard needle.isEmpty, !items.isEmpty else { return rows }
            let urls = items.map(\.url)
            func action(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) {
                rows.append(ToolItem(id: "act-" + id, title: title, subtitle: subtitle, icon: .symbol(symbol)) { run() })
            }
            action("compress", "Compress \(urls.count) file\(urls.count == 1 ? "" : "s")", "Makes a zip beside the originals", "doc.zipper") { shelf.compress() }
            if urls.contains(where: FileActions.isArchive) { action("extract", "Extract archives", "Unpacks each into a folder", "archivebox") { shelf.extract() } }
            if urls.contains(where: FileActions.isImage) {
                action("png", "Convert images to PNG", "Originals are untouched", "photo") { shelf.convertImages(to: .png) }
                action("jpeg", "Convert images to JPEG", "Originals are untouched", "photo") { shelf.convertImages(to: .jpeg) }
                action("shrink", "Shrink images", "Longest side 1600 px, as copies", "arrow.down.right.and.arrow.up.left") { shelf.shrinkImages() }
            }
            if urls.filter(FileActions.isPDF).count > 1 { action("pdf", "Merge PDFs", "One PDF from the shelf's PDFs", "doc.on.doc") { shelf.mergePDFs() } }
            action("phone", "Send to iPhone", "Copies to iCloud Drive › Fluence Files", "iphone") { shelf.sendToPhone() }
            action("rename", "Smart Rename…", "Pattern, photo dates or text from scans, with a preview and undo", "pencil.and.list.clipboard") {
                SmartRenameModel.shared.clear(); SmartRenameModel.shared.add(urls)
                navigation.path.append(.tool(LauncherTool.smartRename.id))
            }
            if ToolSettings.shared.isEnabled(.folderRules) {
                FRStore.shared.loadIfNeeded()
                for folder in FRStore.shared.config.folders where !folder.rules.isEmpty {
                    action("rules-" + folder.id.uuidString, "Sort with \(folder.name)'s rules", "Folder Rules shows what would change before anything does", "folder.badge.gearshape") {
                        FRSendToRules.send(urls, to: folder)
                    }
                }
            }
            action("clear", "Clear the Shelf", "Forgets the files; nothing is deleted", "trash") { shelf.clear() }
            return rows
        }
    }
}

extension LauncherTool {
    @MainActor static let shelf = LauncherTool(
        id: "shelf", title: "Shelf", summary: "Files you set aside, with compress, convert, merge and send actions",
        symbol: "tray.full", tint: .teal, keywords: ["shelf", "stash", "files", "drop", "compress", "convert images", "merge pdf", "tray"],
        screen: { dismiss in AnyView(ShelfScreen(dismiss: dismiss)) }
    )
}
