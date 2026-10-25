import SwiftUI

extension LauncherTool {
    @MainActor static let smartRename = LauncherTool(
        id: "smart-rename", title: "Smart Rename",
        summary: "Batch-rename files from a pattern, photo dates or the text in a scan, with a live preview and undo",
        symbol: "pencil.and.list.clipboard", tint: .orange,
        keywords: ["rename", "batch rename", "bulk rename", "rename files", "renamer", "exif", "ocr", "file names", "sequence", "numbering"],
        screen: { dismiss in AnyView(SmartRenameScreen(dismiss: dismiss)) },
        options: { AnyView(SmartRenameOptions()) },
        jarvis: [.smartRename]
    )
}

/// The tool's page in Settings: what it does and how its safety works.
struct SmartRenameOptions: View {
    var body: some View {
        Section("How it works") {
            Label("Open Smart Rename with files selected in Finder, or add files with the plus button.", systemImage: "folder")
            Label("Type a pattern with tokens like {date:yyyy-MM-dd}, {n:3}, {camera} or {text}. The table shows every new name before anything changes.", systemImage: "eye")
            Label("A file is never overwritten. If a name is taken, a number is added (or the row is held back).", systemImage: "lock.shield")
            Label("Undo puts a whole batch back, even after Fluence Launcher quits.", systemImage: "arrow.uturn.backward")
        }
        Section("Tokens") {
            ForEach(RenameTokens.all, id: \.token) { info in
                LabeledContent(info.insert) { Text(info.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            }
        }
    }
}
