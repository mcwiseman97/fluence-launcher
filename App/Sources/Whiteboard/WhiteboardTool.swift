import SwiftUI

extension LauncherTool {
    @MainActor static let whiteboard = LauncherTool(
        id: "whiteboard", title: "Whiteboard",
        summary: "A freeform canvas for sticky notes, shapes, text and connectors that you can pan and zoom",
        symbol: "rectangle.and.pencil.and.ellipsis", tint: .orange,
        keywords: ["whiteboard", "canvas", "sticky notes", "brainstorm", "diagram", "flowchart", "mind map", "board", "miro", "figjam", "sketch"],
        screen: { dismiss in AnyView(WhiteboardScreen(dismiss: dismiss)) },
        options: { AnyView(WhiteboardOptions()) },
        jarvis: [.whiteboard]
    )
}

/// The tool's page in Settings.
struct WhiteboardOptions: View {
    @AppStorage(WBPrefs.snapKey) private var snap = false
    @AppStorage(WBPrefs.gridKey) private var grid = "dots"
    @AppStorage(WBPrefs.stickyColorKey) private var sticky = WBColor.yellow.rawValue
    @AppStorage(WBPrefs.confirmKey) private var confirm = true
    @AppStorage(WBPrefs.reopenKey) private var reopen = true

    var body: some View {
        Section("Canvas") {
            Picker("Background grid", selection: $grid) {
                Text("Dots").tag("dots")
                Text("Lines").tag("lines")
                Text("None").tag("none")
            }
            Toggle("Snap items to the grid", isOn: $snap)
            Picker("New sticky notes", selection: $sticky) {
                ForEach(WBColor.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
        }
        Section("Boards") {
            Toggle("Reopen the board you were last on", isOn: $reopen)
            Toggle("Ask before deleting a board", isOn: $confirm)
        }
        Section("How it works") {
            Label("Double-click empty space for a sticky note, or pick a tool and click or drag. Double-click anything to edit its text.", systemImage: "cursorarrow.click.2")
            Label("Pick the connector tool and drag from one shape to another. Moving a shape keeps its connectors attached.", systemImage: "arrow.up.right")
            Label("Scroll or drag with the hand tool (or hold Space) to move around. Pinch or hold ⌘ and scroll to zoom; ⌘0 fits everything.", systemImage: "hand.draw")
            Label("Shortcuts: V N R O D T C H pick tools, ⌘Z undo, ⌘D duplicate, [ and ] reorder, arrow keys nudge, ⌘Return finishes typing.", systemImage: "keyboard")
        }
        Section("Your data") {
            Label("Boards are saved automatically as files in Application Support/Fluence Launcher/Whiteboard, readable only by you. Nothing leaves your Mac.", systemImage: "lock.shield")
            Label("A board file that can't be read is set aside, never overwritten. “Save as Image” exports a PNG.", systemImage: "square.and.arrow.up")
        }
    }
}
