import Foundation
import Testing
@testable import FluenceTools

@Suite struct SideNotesTests {
    private func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("sidenotes-" + UUID().uuidString, isDirectory: true) }

    @Test func fileRoundTripKeepsEverything() {
        let note = SideNote(folderID: UUID(), text: "---\n# Title\nbody\n", color: .teal, pinned: true, folded: true, order: -3,
                            created: Date(timeIntervalSince1970: 1000), modified: Date(timeIntervalSince1970: 2000))
        let back = SideNoteCodec.decode(SideNoteCodec.encode(note), fallbackID: UUID(), fallbackFolder: UUID())
        #expect(back == note)
    }

    @Test func fileWithoutOurHeaderIsAllText() {
        let foreign = "---\ntitle: x\n---\nhello"
        let note = SideNoteCodec.decode(foreign, fallbackID: UUID(), fallbackFolder: SideLibrary.inboxID)
        #expect(note.text == foreign)
        #expect(SideNoteCodec.decode("---\n", fallbackID: UUID(), fallbackFolder: UUID()).text == "---\n")
        #expect(SideNoteCodec.decode("---\n---\n", fallbackID: UUID(), fallbackFolder: UUID()).text == "---\n---\n")
    }

    @Test func diskSavesTrashesAndRestores() throws {
        let disk = SideNotesDisk(root: temp())
        try disk.prepare()
        var library = disk.load()
        #expect(library.folders.count == 1)
        let note = SideNote(folderID: library.folders[0].id, text: "keep me")
        try disk.save(note)
        try disk.save(library.folders)
        library = disk.load()
        #expect(library.notes.map(\.text) == ["keep me"])
        try disk.trash(note.id)
        #expect(disk.load().notes.isEmpty)
        #expect(disk.trashed().first?.note.text == "keep me")
        _ = try disk.restore(note.id)
        #expect(disk.load().notes.count == 1)
    }

    @Test func plainFileAndConflictCopyAreAdopted() throws {
        let disk = SideNotesDisk(root: temp())
        try disk.prepare()
        try "dropped in".write(to: disk.notesFolder.appendingPathComponent("ideas.md"), atomically: true, encoding: .utf8)
        let note = SideNote(folderID: SideLibrary.inboxID, text: "original")
        try disk.save(note)
        try SideNoteCodec.encode(note).replacingOccurrences(of: "original", with: "conflict")
            .write(to: disk.notesFolder.appendingPathComponent(note.id.uuidString + " 2.md"), atomically: true, encoding: .utf8)
        let first = disk.load()
        #expect(Set(first.notes.map(\.text)) == ["dropped in", "original", "conflict"])
        #expect(Set(first.notes.map(\.id)).count == 3)
        #expect(first.note(note.id)?.text == "original")
        // Loading again finds the same three, not more.
        #expect(Set(disk.load().notes.map(\.id)) == Set(first.notes.map(\.id)))
    }

    @Test func mergeNeverRemovesAndNewerWins() throws {
        let a = SideNotesDisk(root: temp()), b = SideNotesDisk(root: temp())
        try a.prepare(); try b.prepare()
        var shared = SideNote(folderID: SideLibrary.inboxID, text: "old", modified: Date(timeIntervalSince1970: 100))
        try b.save(shared)
        shared.text = "new"; shared.modified = Date(timeIntervalSince1970: 200)
        try a.save(shared)
        try b.save(SideNote(folderID: SideLibrary.inboxID, text: "only b"))
        try b.merge(from: a)
        #expect(Set(b.load().notes.map(\.text)) == ["new", "only b"])
        try a.merge(from: b)
        #expect(Set(a.load().notes.map(\.text)) == ["new", "only b"])
    }

    @Test func backupsAreDatedAndPruned() throws {
        let disk = SideNotesDisk(root: temp())
        let backups = temp()
        try disk.prepare()
        #expect(try disk.backUp(into: backups) == nil)
        try disk.save(SideNote(folderID: SideLibrary.inboxID, text: "x"))
        for day in 0..<5 { try disk.backUp(into: backups, now: Date(timeIntervalSince1970: Double(day) * 86_400 * 2), keep: 3) }
        #expect(SideNotesDisk.backups(in: backups).count == 3)
        #expect(SideNotesDisk(root: SideNotesDisk.backups(in: backups)[0]).load().notes.count == 1)
    }

    @Test func assetPathsStayInside() {
        let disk = SideNotesDisk(root: temp())
        #expect(disk.assetURL("assets/a.png") != nil)
        #expect(disk.assetURL("assets/../../secret") == nil)
        #expect(disk.assetURL("/etc/passwd") == nil)
    }

    @Test func orderingPinningAndDragging() {
        let folder = SideLibrary.inboxID
        var library = SideLibrary()
        library.repair()
        let a = SideNote(folderID: folder, text: "a", order: 0), b = SideNote(folderID: folder, text: "b", order: 1)
        let c = SideNote(folderID: folder, text: "c", order: 2), p = SideNote(folderID: folder, text: "p", pinned: true, order: 9)
        library.notes = [a, b, c, p]
        #expect(library.notes(in: folder).map(\.text) == ["p", "a", "b", "c"])
        library.move(note: c.id, onto: a.id)
        #expect(library.notes(in: folder).map(\.text) == ["p", "c", "a", "b"])
        library.move(note: c.id, onto: b.id)
        #expect(library.notes(in: folder).map(\.text) == ["p", "a", "b", "c"])
        library.move(note: b.id, onto: p.id)
        #expect(library.note(b.id)?.pinned == true)
    }

    @Test func searchNeedsEveryWordTitleFirst() {
        var library = SideLibrary()
        library.repair()
        library.notes = [SideNote(folderID: SideLibrary.inboxID, text: "shopping\nmilk and café", order: 0),
                         SideNote(folderID: SideLibrary.inboxID, text: "Cafe list\nmilk", order: 1)]
        #expect(library.search("cafe milk").map(\.title) == ["shopping", "Cafe list"])
        #expect(library.search("cafe").map(\.title) == ["Cafe list", "shopping"])
        #expect(library.search("tea").isEmpty)
    }

    @Test func linesAreClassified() {
        let text = "# H\n- [ ] a\n[x] b\n- c\n2. d\n> e\n---\n```\n- not\n```\n![p](assets/x.png)\n[f](file:///tmp/f)\n"
        let kinds = SideMarkdown.lines(text).map(\.kind)
        #expect(kinds == [.heading(1), .task(done: false), .task(done: true), .bullet, .numbered, .quote, .separator,
                          .codeFence, .code, .codeFence, .image(alt: "p", path: "assets/x.png"), .file(name: "f", path: "file:///tmp/f"), .text])
        #expect(SideMarkdown.lines("").count == 1)
    }

    @Test func spansFindFormattingAndColors() {
        let text = "**b** *i* ~~s~~ `x*y*` ==h== #ff8800 [a](https://a.b) https://c.d/e. snake_case_name"
        let spans = SideMarkdown.spans(text, lines: SideMarkdown.lines(text))
        let kinds = spans.map(\.kind)
        #expect(kinds.contains(.bold) && kinds.contains(.italic) && kinds.contains(.strike) && kinds.contains(.highlight))
        #expect(kinds.contains(.color("#ff8800")))
        #expect(kinds.contains(.link("https://c.d/e")))
        #expect(spans.filter { $0.kind == .italic }.count == 1)
        #expect(SideMarkdown.title(of: "\n## **Big** day") == "Big day")
    }

    @Test func editsToggleClearIndentAndMove() throws {
        let text = "- [ ] one\n- [x] two\nthree"
        let toggled = try #require(SideMarkdown.toggleTask(in: text, at: 0, selection: NSRange(location: 8, length: 0)))
        #expect(toggled.applied(to: text) == "- [x] one\n- [x] two\nthree")
        #expect(SideMarkdown.clearCompleted(text)?.applied(to: text) == "- [ ] one\nthree")
        let bare = "[] x"
        #expect(SideMarkdown.toggleTask(in: bare, at: 0, selection: NSRange(location: 4, length: 0))?.applied(to: bare) == "[x] x")
        #expect(SideMarkdown.indent(in: "a", selection: NSRange(location: 0, length: 0), outward: false)?.applied(to: "a") == "  a")
        #expect(SideMarkdown.moveLines(in: "a\nb\nc", selection: NSRange(location: 2, length: 0), down: true)?.applied(to: "a\nb\nc") == "a\nc\nb")
        #expect(SideMarkdown.moveLines(in: "a\nb", selection: NSRange(location: 0, length: 0), down: false) == nil)
        let formatted = "# **x** and *y*"
        #expect(SideMarkdown.clearFormatting(in: formatted, selection: NSRange(location: 0, length: 3))?.applied(to: formatted) == "x and y")
    }

    @Test func wrapReturnAndBackspace() throws {
        let wrapped = SideMarkdown.wrap("**", in: "hi there", selection: NSRange(location: 0, length: 2))
        #expect(wrapped.applied(to: "hi there") == "**hi** there")
        let unwrapped = SideMarkdown.wrap("**", in: "**hi** there", selection: wrapped.selection)
        #expect(unwrapped.applied(to: "**hi** there") == "hi there")
        let list = "- [x] done"
        #expect(SideMarkdown.returnEdit(in: list, selection: NSRange(location: 10, length: 0))?.applied(to: list) == "- [x] done\n- [ ] ")
        #expect(SideMarkdown.returnEdit(in: "- ", selection: NSRange(location: 2, length: 0))?.applied(to: "- ") == "")
        #expect(SideMarkdown.returnEdit(in: "9. a", selection: NSRange(location: 4, length: 0))?.applied(to: "9. a") == "9. a\n10. ")
        #expect(SideMarkdown.backspaceEdit(in: "- [ ] a", selection: NSRange(location: 6, length: 0))?.applied(to: "- [ ] a") == "a")
        #expect(SideMarkdown.set(.task, in: "a\nb", selection: NSRange(location: 0, length: 3))?.applied(to: "a\nb") == "- [ ] a\n- [ ] b")
        #expect(SideMarkdown.insertSeparator(in: "a", selection: NSRange(location: 1, length: 0)).applied(to: "a") == "a\n---\n")
    }

    @Test func modifierTapNeedsExactlyThose() {
        var tap = SideModifierTap()
        func feed(_ three: Bool, _ extra: Bool, _ none: Bool, _ time: Double) -> Double? { tap.change(threeDown: three, extra: extra, none: none, time: time) }
        #expect(feed(false, false, false, 0) == nil)
        #expect(feed(true, false, false, 0.05) == nil)
        #expect(feed(false, false, false, 0.2) == nil)
        #expect(feed(false, false, true, 0.25) != nil)
        // The Hyper key: ⇧ arrives with them and leaves first.
        #expect(feed(true, false, false, 1) == nil)
        #expect(feed(false, true, false, 1.01) == nil)
        #expect(feed(true, false, false, 1.1) == nil)
        #expect(feed(false, false, true, 1.2) == nil)
        // Held too long is not a tap; the next tap works.
        #expect(feed(true, false, false, 2) == nil)
        #expect(feed(false, false, true, 3.5) == nil)
        #expect(feed(true, false, false, 4) == nil)
        #expect(feed(false, false, true, 4.1) != nil)
    }
}
