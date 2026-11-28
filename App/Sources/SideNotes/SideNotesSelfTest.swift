import AppKit
import FluenceTools
import SwiftUI

/// `--sidenotes-selftest <folder>`: runs the editor, store, export and automation end to end on scratch notes, shows the
/// panel, writes `report.txt` and pictures into the folder, and quits. It refuses to run on real notes.
@MainActor
enum SideNotesSelfTest {
    private static var lines: [String] = []
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failures += 1 }
        lines.append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    static func run(in folder: URL) {
        guard ProcessInfo.processInfo.environment["FLUENCE_SIDENOTES_DIR"] != nil else {
            print("SIDENOTES selftest: set FLUENCE_SIDENOTES_DIR to a scratch folder first")
            exit(2)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            await body(folder)
            lines.append(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func pause(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private static let sample = """
    # Launch checklist
    - [ ] Write the **release notes** and *proof* them
    - [x] Record a ~~short~~ demo
      - [ ] Add captions
    - Bring `adapter` and the ==blue cable==
    1. First
    2. Second
    > Keep it simple.
    ---
    Brand colors #3E8EF7 and #F5871F, see [Apple](https://apple.com)
    ```
    swift build -c release
    ```
    """

    private static func picture(in folder: URL) -> URL {
        let image = NSImage(size: NSSize(width: 600, height: 260), flipped: false) { rect in
            NSGradient(colors: [.systemTeal, .systemIndigo])?.draw(in: rect, angle: 30)
            return true
        }
        let url = folder.appendingPathComponent("sample.png")
        if let tiff = image.tiffRepresentation, let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
        return url
    }

    private static func body(_ folder: URL) async {
        let store = SideNotesStore.shared
        let settings = SideNotesSettingsStore.shared
        let controller = SideNotesController.shared
        let ui = SideNotesUI.shared
        let original = settings.config
        defer { settings.config = original }
        // Someone may be using the Mac while this runs; their clicks mustn't close the panel under test.
        settings.config.hideOnOutsideClick = false
        check("notes live in the scratch folder", store.disk.root.path.contains(folder.lastPathComponent) || store.disk.root.path.hasPrefix(folder.path), store.disk.root.path)
        check("a new library starts with one folder and a welcome note", store.library.folders.count == 1 && store.library.notes.count == 1)

        // Folders and notes
        let work = store.newFolder("Work", color: .purple)
        let main = store.newNote(sample, in: work, color: .blue)
        let image = picture(in: folder)
        let attached = folder.appendingPathComponent("plan.pdf")
        try? Data("pdf".utf8).write(to: attached)
        let media = store.newNote(store.markdown(for: image) + "\n" + store.markdown(for: attached) + "\n", in: work, color: .green)
        check("a dropped picture is copied into the library", store.library.note(media)?.text.contains("](assets/") == true)
        check("a dropped file is kept as a link", store.library.note(media)?.text.contains("[plan.pdf](file:") == true)
        let board = NSPasteboard(name: NSPasteboard.Name("fluence.sidenotes.selftest"))
        defer { board.releaseGlobally() }
        let textFile = folder.appendingPathComponent("import.txt")
        try? "Imported words\nsecond line".write(to: textFile, atomically: true, encoding: .utf8)
        board.clearContents(); board.writeObjects([textFile as NSURL])
        let imported = store.addNotes(from: board, in: work)
        check("a text file imports with its words", imported.count == 1 && store.library.note(imported[0])?.text == "Imported words\nsecond line")
        board.clearContents(); board.setString("from the clipboard", forType: .string)
        check("clipboard text becomes a note", store.addNotes(from: board, in: work).count == 1)
        store.flush()
        check("notes are written as files", FileManager.default.fileExists(atPath: store.disk.noteFile(main).path))

        // Changes made outside are picked up
        var outside = store.library.note(main)!
        outside.text += "\nAdded elsewhere"
        outside.modified = Date()
        try? store.disk.save(outside)
        await pause(1600)
        check("an edit made outside shows up", store.library.note(main)?.text.hasSuffix("Added elsewhere") == true)

        // The panel and editor
        SideNotesActions.folder = work
        controller.show()
        await pause(900)
        check("the panel shows", controller.isShown && controller.contentView?.window?.isVisible == true)
        ui.focus(main)
        await pause(600)
        if let view = ui.editor(main), let window = view.window {
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.insertText("\n- [ ] typed", replacementRange: view.selectedRange())
            view.insertNewline(nil)
            view.insertText("next", replacementRange: view.selectedRange())
            check("Return continues a to-do list", view.string.hasSuffix("- [ ] typed\n- [ ] next"), String(view.string.suffix(40)))
            view.run(.toggleDone)
            check("⌘Return ticks the to-do", view.string.hasSuffix("- [x] next"))
            view.run(.clearCompleted)
            check("completed to-dos clear", !view.string.contains("- [x]"))
            view.undoManager?.undo()
            check("undo brings them back", view.string.contains("- [x]"))
            let word = (view.string as NSString).range(of: "First")
            view.setSelectedRange(word)
            view.run(.bold)
            check("bold wraps the selection", view.string.contains("1. **First**"))
            window.makeFirstResponder(view)
            func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
                if !(flags.contains(.command) && window.performKeyEquivalent(with: event)) { window.sendEvent(event) }
            }
            view.setSelectedRange((view.string as NSString).range(of: "Second"))
            press(34, "i", [.command])
            check("⌘I makes the selection italic", view.string.contains("2. *Second*"))
            press(51, "\u{7f}", [.control, .option])
            check("⌃⌥⌫ clears formatting", view.string.contains("2. Second"))
            view.setSelectedRange((view.string as NSString).range(of: "adapter"))
            view.run(.highlight)
            view.run(.highlight)
            await pause(500)
            window.displayIfNeeded()
            Self.window(controller, to: folder.appendingPathComponent("panel-toolbar.png"))
            view.hideToolbar()
            press(53, "\u{1b}", [])
            await pause(500)
            check("Esc closes the panel", !controller.isShown)
            controller.show()
            await pause(600)
            check("typing reaches the store", store.library.note(main)?.text == view.string)
            check("the editor grows with its note", (ui.editor(main)?.frame.height ?? 0) > 200)
        } else {
            check("the editor is on screen", false)
        }
        window(controller, to: folder.appendingPathComponent("panel-glass.png"))
        await pause(400)

        // Search, fold, pin, move, duplicate
        SideNotesActions.startSearch()
        ui.query = "release captions"
        await pause(500)
        check("search finds by every word", store.library.search(ui.query).map(\.id) == [main])
        window(controller, to: folder.appendingPathComponent("panel-search.png"))
        SideNotesActions.endSearch()
        store.setFolded(main, true)
        store.togglePin(media)
        check("a pinned note goes to the top", store.library.notes(in: work).first?.id == media)
        let copy = store.duplicate(media)
        check("duplicate copies the words", copy.flatMap { store.library.note($0)?.text } == store.library.note(media)?.text)
        await pause(500)
        window(controller, to: folder.appendingPathComponent("panel-folded.png"))
        store.setFolded(main, false)

        // Delete and undo
        let doomed = store.newNote("delete me", in: work)
        SideNotesActions.delete(doomed)
        check("delete moves to Recently Deleted", store.library.note(doomed) == nil && store.disk.trashed().contains { $0.note.id == doomed })
        store.restore(doomed)
        ui.toast = nil
        check("undo restores it", store.library.note(doomed)?.text == "delete me")

        // Themes and sides
        for (theme, name) in [(SideThemeID.paper, "paper"), (.midnight, "midnight")] {
            settings.config.theme = theme
            settings.config.colorStyle = theme == .paper ? .card : .dot
            await pause(700)
            window(controller, to: folder.appendingPathComponent("panel-\(name).png"))
        }
        settings.config.theme = .glass
        settings.config.colorStyle = .stripe
        settings.config.edge = .left
        await pause(600)
        if let frame = controller.contentView?.window?.frame, let screen = controller.contentView?.window?.screen {
            check("the panel moves to the left edge", abs(frame.minX - screen.visibleFrame.minX - 8) < 2, "\(frame)")
        }
        settings.config.edge = .right
        await pause(400)
        ui.ask = .init(title: "New folder", field: "", confirm: "Create") { _ in }
        await pause(500)
        window(controller, to: folder.appendingPathComponent("panel-ask.png"))
        ui.ask = nil

        settings.config.appearance = .light
        await pause(800)
        window(controller, to: folder.appendingPathComponent("panel-light.png"))
        settings.config.appearance = .system
        await pause(300)

        // Copy, paste and undo come from the app's Edit menu, which a panel that never activates still uses.
        func menuKeys(_ menu: NSMenu?) -> Set<String> {
            Set((menu?.items ?? []).flatMap { item in item.submenu.map { Array(menuKeys($0)) } ?? [item.keyEquivalent] })
        }
        check("the Edit menu has cut, copy, paste, undo and select all", menuKeys(NSApp.mainMenu).isSuperset(of: ["x", "c", "v", "z", "a"]))

        // Dependent entries follow the tool's switch
        ToolSettings.shared.setEnabled(.sideNotes, false)
        await pause(300)
        check("switching Side Notes off closes it and its entries", !controller.isShown && !ToolSettings.shared.isEnabled(.sideNoteNew))
        ToolSettings.shared.setEnabled(.sideNotes, true)
        await pause(300)
        controller.show()
        await pause(400)

        // Export
        if let note = store.library.note(main), let bitmap = SideNotesExport.image(of: note), let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: folder.appendingPathComponent("export-note.png"))
            check("a note exports as a picture", bitmap.pixelsWide > 800 && bitmap.pixelsHigh > 400, "\(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
        } else { check("a note exports as a picture", false) }
        if let note = store.library.note(media), let data = SideNotesExport.image(of: note)?.representation(using: .png, properties: [:]) {
            try? data.write(to: folder.appendingPathComponent("export-media.png"))
        }
        if let note = store.library.note(main) {
            let web = SideNotesExport.page(note, forPrint: false)
            check("a note renders as a web page with the Markdown tool's engine", web.contains("<h1") && web.contains("<strong>release notes</strong>")
                  && web.contains("type=\"checkbox\"") && web.contains("<mark>blue cable</mark>"))
            let pdf = folder.appendingPathComponent("note.pdf")
            let written = await MarkdownExport.writePDF(html: SideNotesExport.page(note, forPrint: true), to: pdf)
            check("a note exports as a PDF", written)
        }
        if let note = store.library.note(media) {
            check("a web page carries the note's pictures", SideNotesExport.page(note, forPrint: false).contains("src=\"data:image"))
        }
        let out = try? SideNotesExport.export(store.library.notes(in: work), name: "Work", into: folder)
        let written = (out.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }) ?? []
        check("a folder exports as Markdown with its pictures", written.contains("assets") && written.filter { $0.hasSuffix(".md") }.count == store.library.notes(in: work).count, "\(written)")

        // Automation
        let made = SideNotesAutomation.create("From a script", folder: "Scripts")
        check("automation creates a note and folder", store.library.note(made)?.folderID == store.library.folder(named: "scripts")?.id)
        check("automation finds it by title and link", SideNotesAutomation.note("from a script")?.id == made && SideNotesAutomation.note(SideNotesAutomation.link(made))?.id == made)
        check("automation appends", SideNotesAutomation.change("From a script", text: "more", appending: true) && store.library.note(made)?.text == "From a script\nmore")
        FluenceActions.handle(URL(string: "fluence://sidenotes/new?text=Linked%20note&folder=Nope")!)
        await pause(400)
        check("a link adds a note without making folders", store.library.notes.contains { $0.text == "Linked note" } && store.library.folder(named: "Nope") == nil)
        for source in ["list side folders", "search side notes \"captions\"", "get side note \"From a script\""] {
            var error: NSDictionary?
            // Addressed to this process itself, so no permission is needed and no other copy can answer.
            let script = NSAppleScript(source: "tell application \"\(Bundle.main.bundlePath)\" to \(source)")
            let result = script?.executeAndReturnError(&error)
            check("AppleScript: \(source)", error == nil && result?.stringValue?.isEmpty == false,
                  error.map { "\($0[NSAppleScript.errorMessage] ?? $0)" } ?? String(result?.stringValue?.prefix(60) ?? ""))
        }

        // The settings page, for a look
        let page = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 660, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.contentView = NSHostingView(rootView: ToolSettingsPage(tool: .sideNotes))
        page.orderBack(nil)
        await pause(900)
        shot(page, to: folder.appendingPathComponent("settings-top.png"))
        if let scroll = scrollView(in: page.contentView!), let document = scroll.documentView {
            for (index, name) in ["settings-middle", "settings-bottom"].enumerated() {
                let travel = max(document.frame.height - scroll.contentView.bounds.height, 0)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: index == 0 ? travel * 0.5 : travel))
                scroll.reflectScrolledClipView(scroll.contentView)
                await pause(500)
                shot(page, to: folder.appendingPathComponent(name + ".png"))
            }
        }
        page.close()

        // Backups
        check("backup now makes a copy", store.backUpNow() && !SideNotesDisk.backups(in: SideNotesStore.backupsFolder).isEmpty)

        // Hiding
        controller.hide()
        await pause(500)
        check("the panel hides", !controller.isShown && controller.contentView?.window?.isVisible != true)
        let bar = NSApp.windows.first { $0.identifier == ScreenGrabber.chromeIdentifier && $0.frame.height == 76 && $0.frame.width == 16 && $0.isVisible }
        check("the Open Bar is back at the edge", bar != nil && bar?.screen.map { abs(bar!.frame.maxX - $0.visibleFrame.maxX) < 1 } == true)
        if let bar { shot(bar, to: folder.appendingPathComponent("openbar.png")) }
        controller.toggle()
        await pause(400)
        check("toggle opens it again", controller.isShown)
        controller.hide(animated: false)
        check("everything is saved", store.library.notes.allSatisfy { note in
            (try? String(contentsOf: store.disk.noteFile(note.id), encoding: .utf8))?.hasSuffix(note.text) == true
        })
    }

    /// Asks the shell running the test for a picture of the panel's window (it works even while the window sits behind
    /// others), so the app itself never needs Screen Recording access. Without a helper this just moves on.
    private static func window(_ controller: SideNotesController, to url: URL) {
        if let window = controller.contentView?.window { shot(window, to: url) }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    private static func shot(_ window: NSWindow, to url: URL) {
        guard ProcessInfo.processInfo.environment["FLUENCE_TEST_SHOTS"] == "1" else { return }
        let request = url.appendingPathExtension("req")
        try? "\(window.windowNumber)".write(to: request, atomically: true, encoding: .utf8)
        for _ in 0..<40 where FileManager.default.fileExists(atPath: request.path) { usleep(100_000) }
    }
}
