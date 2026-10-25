import SwiftUI

extension LauncherTool {
    @MainActor static let diskExplorer = LauncherTool(
        id: "disk-explorer", title: "Disk Explorer",
        summary: "See what's using your disk space as a map, then move it or send it to the Trash",
        symbol: "chart.pie", tint: .indigo,
        keywords: ["disk", "space", "storage", "treemap", "disk usage", "what's using space", "big files", "large files", "free up", "daisydisk", "disk map", "clean up"],
        screen: { dismiss in AnyView(DiskExplorerScreen(dismiss: dismiss)) },
        options: { AnyView(DiskExplorerOptions()) },
        jarvis: [.diskExplorer]
    )
}

/// The tool's page in Settings: what it does and how its safety works.
struct DiskExplorerOptions: View {
    var body: some View {
        Section("How it works") {
            Label("Pick a drive or folder. Disk Explorer reads it in the background and draws a map where bigger squares are bigger things.", systemImage: "chart.pie")
            Label("Click a square to select it, double-click a folder to look inside, and use the path at the top to go back out.", systemImage: "hand.tap")
            Label("Color the map by type, by size or by how long since each thing changed to spot old, large leftovers.", systemImage: "paintpalette")
        }
        Section("Safety") {
            Label("Nothing is ever deleted outright. “Move to Trash” can be put back from the Trash or with Undo here.", systemImage: "trash")
            Label("Every action shows exactly what will happen first. Press Return to confirm or Escape to cancel.", systemImage: "checkmark.shield")
            Label("The system, your home and its main folders, keychains, SSH keys, Photos libraries and this app can't be removed from here.", systemImage: "lock.shield")
            Label("“Move to…” never replaces a file: a taken name gets a number. Moving to another drive copies first and only then sends the original to the Trash.", systemImage: "folder.badge.plus")
        }
        Section("Good to know") {
            Label("Sizes are the space used on disk. Copies made with clones share space, so deleting one may free less than it shows.", systemImage: "info.circle")
            Label("Add Fluence Launcher to Full Disk Access in System Settings to read protected folders like Mail and Photos.", systemImage: "externaldrive.badge.checkmark")
        }
    }
}
