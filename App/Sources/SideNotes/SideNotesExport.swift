import AppKit
import FluenceTools
import SwiftUI
import UniformTypeIdentifiers

/// Getting notes out: pictures, Markdown files and the share menu.
@MainActor
enum SideNotesExport {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func fileName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        return String((cleaned.isEmpty ? "Note" : cleaned).prefix(60))
    }

    // MARK: Picture

    /// The note as it looks in the panel, on its card, at twice the size.
    static func image(of note: SideNote, store: SideNotesStore = .shared) -> NSBitmapImageRep? {
        var config = SideNotesSettingsStore.shared.config
        config.fontSize = max(config.fontSize, 13)
        var theme = SideTheme.resolve(config)
        let appearance = theme.scheme ?? NSApp.effectiveAppearance
        var background = theme.background
        var card = theme.card
        appearance.performAsCurrentDrawingAppearance {
            if theme.glass {
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                background = dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                card = dark ? NSColor(white: 0.17, alpha: 1) : .white
                theme.text = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.1, alpha: 1)
                theme.secondary = theme.text.withAlphaComponent(0.55)
                theme.accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
            }
        }

        let margin: CGFloat = 24, padding: CGFloat = 20, width: CGFloat = 460
        let text = SideNoteTextView.make()
        text.forExport = true
        text.assets = store.disk
        text.appearance = appearance
        text.isContinuousSpellCheckingEnabled = false
        text.style = SideEditorStyle(config: config, theme: theme)
        text.string = note.text
        text.restyle()
        let textWidth = width - padding * 2
        // Twice: pictures size themselves from the width, which is only known after the first pass.
        _ = text.height(for: textWidth)
        text.restyle()
        let height = min(text.height(for: textWidth), 6000)
        text.frame = NSRect(x: margin + padding, y: margin + padding, width: textWidth, height: height)

        let size = NSSize(width: width + margin * 2, height: height + padding * 2 + margin * 2)
        let root = SideExportBackdrop(frame: NSRect(origin: .zero, size: size))
        root.appearance = appearance
        root.background = background
        root.card = note.color.nsColor.map { card.blended(withFraction: config.colorStyle == .card ? 0.24 : 0, of: $0) ?? card } ?? card
        root.stripe = config.colorStyle == .card ? nil : note.color.nsColor
        root.margin = margin
        root.addSubview(text)

        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        root.cacheDisplay(in: root.bounds, to: bitmap)
        return bitmap
    }

    private static func png(_ id: UUID) -> Data? {
        SideNotesStore.shared.library.note(id).flatMap { image(of: $0) }?.representation(using: .png, properties: [:])
    }

    static func saveImage(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id), let data = png(id) else { SideNotesUI.shared.flash("Couldn't draw the note"); return }
        save(data, name: fileName(note.title) + ".png", type: .png)
    }

    static func copyImage(_ id: UUID) {
        guard let data = png(id) else { SideNotesUI.shared.flash("Couldn't draw the note"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        SideNotesUI.shared.flash("Picture copied")
    }

    // MARK: Markdown

    static func saveMarkdown(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(note.title) + ".md"
        SideNotesController.shared.runModal {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try write(note, to: url, assetsBeside: url.deletingLastPathComponent())
            } catch {
                SideNotesUI.shared.flash("Couldn't save: \(error.localizedDescription)")
            }
        }
    }

    /// The Markdown, with the pictures it uses copied into an `assets` folder next to it.
    static func write(_ note: SideNote, to url: URL, assetsBeside folder: URL) throws {
        try Data(note.text.utf8).write(to: url, options: .atomic)
        for line in SideMarkdown.lines(note.text) {
            guard case .image(_, let path) = line.kind, path.hasPrefix("assets/"), let source = SideNotesStore.shared.disk.assetURL(path) else { continue }
            let target = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        }
    }

    /// Writes one `.md` file per note into a new folder; existing files are never replaced.
    @discardableResult
    static func export(_ notes: [SideNote], name: String, into parent: URL) throws -> URL {
        var folder = parent.appendingPathComponent(fileName(name), isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent(fileName(name) + " \(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for note in notes {
            let base = fileName(note.title)
            var url = folder.appendingPathComponent(base + ".md")
            var copy = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent("\(base) \(copy).md")
                copy += 1
            }
            try write(note, to: url, assetsBeside: folder)
        }
        return folder
    }

    static func exportFolder(_ notes: [SideNote], name: String) {
        guard !notes.isEmpty else { SideNotesUI.shared.flash("Nothing to export"); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "\(notes.count) note\(notes.count == 1 ? "" : "s") will be written as Markdown files."
        SideNotesController.shared.runModal {
            guard panel.runModal() == .OK, let parent = panel.url else { return }
            do {
                let folder = try export(notes, name: name, into: parent)
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            } catch {
                SideNotesUI.shared.flash("Couldn't export: \(error.localizedDescription)")
            }
        }
    }

    private static func save(_ data: Data, name: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        SideNotesController.shared.runModal {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) } catch { SideNotesUI.shared.flash("Couldn't save: \(error.localizedDescription)") }
        }
    }

    // MARK: Web page and PDF (the Markdown tool's engine, page style and printer)

    static func page(_ note: SideNote, forPrint: Bool) -> String {
        let options = MDOptions(baseDirectory: SideNotesStore.shared.disk.root, allowRemoteImages: false, embedLocalImages: true)
        let output = MarkdownEngine.render(SideMarkdown.forRendering(note.text), options: options)
        return MarkdownPage.exportDocument(title: note.title, output: output, includeProperties: false, remoteImages: false,
                                           width: forPrint ? .full : .comfortable, forcedLight: forPrint)
    }

    static func saveHTML(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id) else { return }
        save(Data(page(note, forPrint: false).utf8), name: fileName(note.title) + ".html", type: .html)
    }

    static func copyHTML(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id) else { return }
        let options = MDOptions(baseDirectory: SideNotesStore.shared.disk.root, allowRemoteImages: false, embedLocalImages: true)
        let body = MarkdownEngine.render(SideMarkdown.forRendering(note.text), options: options).html
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .html)
        NSPasteboard.general.setString(body, forType: .string)
        SideNotesUI.shared.flash("Copied the HTML")
    }

    static func savePDF(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(note.title) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        var target: URL?
        SideNotesController.shared.runModal { if panel.runModal() == .OK { target = panel.url } }
        guard let target else { return }
        let html = page(note, forPrint: true)
        Task { @MainActor in
            let ok = await MarkdownExport.writePDF(html: html, to: target)
            SideNotesUI.shared.flash(ok ? "Exported the PDF" : "Couldn't export the PDF")
        }
    }

    // MARK: Share

    /// The system share menu (Mail, Messages, Notes, Reminders, AirDrop and whatever else is installed).
    static func share(_ id: UUID) {
        guard let note = SideNotesStore.shared.library.note(id), let view = SideNotesController.shared.contentView else { return }
        var items: [Any] = [note.text]
        for line in SideMarkdown.lines(note.text) {
            if case .image(_, let path) = line.kind, let url = SideNotesStore.shared.disk.assetURL(path) { items.append(url) }
        }
        let picker = NSSharingServicePicker(items: items)
        let mouse = view.window?.mouseLocationOutsideOfEventStream ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        let point = view.convert(mouse, from: nil)
        DispatchQueue.main.async {
            picker.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
    }
}

private final class SideExportBackdrop: NSView {
    var background = NSColor.white
    var card = NSColor.white
    var stripe: NSColor?
    var margin: CGFloat = 24
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        let area = bounds.insetBy(dx: margin, dy: margin)
        let shape = NSBezierPath(roundedRect: area, xRadius: 16, yRadius: 16)
        card.setFill()
        shape.fill()
        if let stripe {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            stripe.setFill()
            NSRect(x: area.minX, y: area.minY, width: 6, height: area.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
