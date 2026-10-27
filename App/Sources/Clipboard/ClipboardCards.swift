import AppKit
import FluenceData
import FluenceTools
import SwiftUI

// MARK: - Clicks, dragging and the right-click menu

/// Sits over a card. A click selects (a double click copies), a drag carries the item out to any app, and a right
/// click opens the card's menu. SwiftUI's own gestures can't start a drag with several files in it.
struct ClipInteraction: NSViewRepresentable {
    var onClick: (_ clickCount: Int) -> Void
    var dragPayload: () -> (writers: [NSPasteboardWriting], image: NSImage)?
    var menu: () -> NSMenu?

    func makeNSView(context: Context) -> InteractionView { InteractionView() }

    func updateNSView(_ view: InteractionView, context: Context) {
        view.onClick = onClick
        view.dragPayload = dragPayload
        view.menuProvider = menu
    }

    final class InteractionView: NSView, NSDraggingSource {
        var onClick: (Int) -> Void = { _ in }
        var dragPayload: () -> (writers: [NSPasteboardWriting], image: NSImage)? = { nil }
        var menuProvider: () -> NSMenu? = { nil }
        private var downEvent: NSEvent?
        private var dragging = false

        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            downEvent = event
            dragging = false
            onClick(event.clickCount)
        }

        override func mouseDragged(with event: NSEvent) {
            guard !dragging, let down = downEvent else { return }
            let from = down.locationInWindow, to = event.locationInWindow
            guard hypot(to.x - from.x, to.y - from.y) > 4, let payload = dragPayload(), !payload.writers.isEmpty else { return }
            dragging = true
            let local = convert(from, from: nil)
            let items = payload.writers.enumerated().map { index, writer -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: writer)
                let size = payload.image.size
                let offset = CGFloat(min(index, 4)) * 5
                item.setDraggingFrame(NSRect(x: local.x - size.width / 2 + offset, y: local.y - size.height / 2 - offset, width: size.width, height: size.height),
                                      contents: payload.image)
                return item
            }
            beginDraggingSession(with: items, event: down, source: self)
        }

        override func mouseUp(with event: NSEvent) { downEvent = nil }

        override func menu(for event: NSEvent) -> NSMenu? {
            onClick(1)
            return menuProvider()
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic] : .copy
        }
    }
}

/// Runs a closure when a menu item is chosen.
private final class MenuClosure: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

/// The right-click menu of a clipboard item.
@MainActor
enum ClipContextMenu {
    static func make(for entry: ClipboardEntry, model: ClipboardBrowserModel) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, symbol: String? = nil, to target: NSMenu, _ run: @escaping () -> Void) {
            let action = MenuClosure(run)
            let item = NSMenuItem(title: title, action: #selector(MenuClosure.fire), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            target.addItem(item)
        }
        func submenu(_ title: String, symbol: String, in target: NSMenu) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            let sub = NSMenu(title: title)
            item.submenu = sub
            target.addItem(item)
            return sub
        }

        add("Copy", symbol: "doc.on.doc", to: menu) { model.copy(entry) }
        add("Paste", symbol: "arrow.down.doc", to: menu) { model.paste(entry) }
        add(entry.isPinned ? "Unpin" : "Pin", symbol: entry.isPinned ? "pin.slash" : "pin", to: menu) { model.togglePin(entry) }
        menu.addItem(.separator())

        switch entry.clipCategory {
        case .color:
            if let color = ColorParser.parse(entry.text ?? "") {
                for (verb, symbol, paste) in [("Copy as", "paintpalette", false), ("Paste as", "arrow.down.doc", true)] {
                    let top = submenu(verb, symbol: symbol, in: menu)
                    for group in ColorFormat.Group.allCases {
                        let sub = submenu(group.rawValue, symbol: "circle.grid.2x2", in: top)
                        for format in ColorFormat.allCases where format.group == group {
                            let value = format.string(for: color)
                            add("\(format.title)    \(value)", to: sub) { paste ? model.paste(entry, colorFormat: format) : model.copy(entry, colorFormat: format) }
                        }
                    }
                }
            }
        case .link:
            add("Open in Browser", symbol: "safari", to: menu) { ClipboardActions.open(entry) }
        case .file, .media:
            if !entry.filePaths.isEmpty {
                add("Open", symbol: "arrow.up.forward.app", to: menu) { ClipboardActions.open(entry) }
                add("Show in Finder", symbol: "folder", to: menu) { ClipboardActions.reveal(entry) }
                add("Copy Path", symbol: "text.cursor", to: menu) { ClipboardActions.copyPaths(entry); model.show("Path copied") }
            } else {
                add("Open", symbol: "arrow.up.forward.app", to: menu) { ClipboardActions.open(entry) }
            }
        case .text, .code:
            let sub = submenu("Copy as", symbol: "textformat", in: menu)
            for transform in [TextTransform.uppercase, .lowercase, .titleCase, .trimmed, .singleLine, .camelCase, .snakeCase, .kebabCase, .sorted, .unique] {
                add(transform.rawValue, to: sub) { model.copy(entry, transform: transform) }
            }
        }
        menu.addItem(.separator())
        add("Quick Look", symbol: "eye", to: menu) { model.selection = entry.id; model.showPreview() }
        add("Delete", symbol: "trash", to: menu) { model.delete(entry) }
        return menu
    }
}

// MARK: - Card

private enum Ink {
    static var primary: Color { Theme.active.id == .current ? .primary : Theme.active.ink }
    static var secondary: Color { WDStyle.secondary }
}

/// One clipboard item, drawn for its column: a snippet of text, highlighted code, a link broken into host and path,
/// the icon of a file, a thumbnail, a color swatch.
struct ClipCard: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let isSelected: Bool
    var compact = false
    let model: ClipboardBrowserModel

    @State private var hovering = false

    /// A selected color offers HEX, RGB and the rest right on the card.
    private var showsFormats: Bool { isSelected && entry.clipCategory == .color && !compact }

    var body: some View {
        let theme = Theme.active
        let radius = theme.id == .current ? 14 : theme.rowRadius + 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: compact ? 4 : 7) {
                ClipContent(entry: entry, style: style, compact: compact)
                if !compact { ClipFooter(entry: entry, showSource: style == .list) }
                // Room for the format buttons that appear on a selected color.
                if showsFormats { Color.clear.frame(height: 26) }
            }
            .padding(compact ? 8 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            ClipInteraction(
                onClick: { count in
                    model.selection = entry.id
                    if count >= 2 { model.copy(entry) }
                },
                dragPayload: {
                    let writers = ClipboardDragFiles.writers(for: entry)
                    return writers.isEmpty ? nil : (writers, ClipboardDragFiles.dragImage(for: entry))
                },
                menu: { ClipContextMenu.make(for: entry, model: model) }
            )

            if showsFormats {
                ColorFormatBar(entry: entry, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(8)
            }

            if hovering { ClipHoverBar(entry: entry, model: model).padding(6).transition(.opacity) }
        }
        .background {
            if isSelected { SelectionHighlight(cornerRadius: radius) } else { shape.fill(WDStyle.cardFill) }
        }
        .overlay { if !isSelected { shape.strokeBorder(WDStyle.cardStroke, lineWidth: 0.75).allowsHitTesting(false) } }
        .clipShape(shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .id(entry.id)
        .help(entry.preview)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.preview.isEmpty ? entry.clipCategory.title : entry.preview)
        .accessibilityValue(ClipFormat.subtitle(entry) + (entry.isPinned ? " · Pinned" : ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selection = entry.id; model.copy(entry) }
        .accessibilityIdentifier("clip:" + entry.id.uuidString)
    }
}

/// HEX, RGB and HSL buttons and a menu of every other format, for the color under selection: each copies the color in
/// that format.
private struct ColorFormatBar: View {
    let entry: ClipboardEntry
    let model: ClipboardBrowserModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach([ColorFormat.hex, .rgb, .hsl], id: \.self) { format in
                Button { model.copy(entry, colorFormat: format) } label: {
                    Text(format.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize().padding(.horizontal, 7).frame(height: 22)
                        .background(Capsule().fill(WDStyle.accent.opacity(0.22)))
                        .overlay(Capsule().strokeBorder(WDStyle.accent.opacity(0.5), lineWidth: 0.75))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Ink.primary)
                .help("Copy as \(format.title)")
                .accessibilityLabel("Copy as \(format.title)")
                .accessibilityIdentifier("clip-format-\(format.rawValue):" + entry.id.uuidString)
            }
            Menu {
                ForEach(ColorFormat.Group.allCases, id: \.self) { group in
                    Section(group.rawValue) {
                        ForEach(ColorFormat.allCases.filter { $0.group == group }) { format in
                            Button(format.title) { model.copy(entry, colorFormat: format) }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 10.5, weight: .bold)).frame(width: 26, height: 22)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                    .contentShape(Capsule())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Ink.primary)
            .accessibilityLabel("More color formats")
            .accessibilityIdentifier("clip-format-more:" + entry.id.uuidString)
            Spacer(minLength: 0)
        }
    }
}

/// Pin, copy and delete, which appear over a card under the pointer.
private struct ClipHoverBar: View {
    let entry: ClipboardEntry
    let model: ClipboardBrowserModel

    var body: some View {
        HStack(spacing: 2) {
            button(entry.isPinned ? "pin.slash.fill" : "pin.fill", label: entry.isPinned ? "Unpin" : "Pin", id: "pin") { model.togglePin(entry) }
            button("doc.on.doc", label: "Copy", id: "copy") { model.copy(entry) }
            button("trash", label: "Delete", id: "delete") { model.delete(entry) }
        }
        .padding(2)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func button(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).frame(width: 22, height: 22).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Ink.primary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("clip-\(id):" + entry.id.uuidString)
    }
}

private struct ClipFooter: View {
    let entry: ClipboardEntry
    let showSource: Bool

    var body: some View {
        HStack(spacing: 5) {
            if showSource, let icon = AppIcons.icon(for: entry.sourceApp) {
                Image(nsImage: icon).resizable().frame(width: 12, height: 12)
            }
            Text(footerText).lineLimit(1)
            Spacer(minLength: 4)
            if entry.cleanedParams > 0 {
                Label("Cleaned", systemImage: "sparkles").labelStyle(.titleAndIcon).foregroundStyle(WDStyle.good)
                    .help("\(entry.cleanedParams) tracking parameter\(entry.cleanedParams == 1 ? "" : "s") removed")
            }
            if entry.isPinned { Image(systemName: "pin.fill").foregroundStyle(WDStyle.accent).accessibilityHidden(true) }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(WDStyle.tertiary)
    }

    private var footerText: String {
        let time = entry.createdAt.formatted(.relative(presentation: .named))
        guard showSource, let app = SourceNames.name(for: entry.sourceApp) else { return time }
        return app + " · " + time
    }
}

/// Text the subtitle and the accessibility value share.
enum ClipFormat {
    @MainActor
    static func subtitle(_ entry: ClipboardEntry) -> String {
        var parts = [entry.clipCategory.title]
        if entry.clipCategory == .code, let language = entry.language { parts = [CodeDetector.title(for: language)] }
        if let app = SourceNames.name(for: entry.sourceApp) { parts.append(app) }
        switch entry.kind {
        case "image": if entry.imageWidth > 0 { parts.append("\(entry.imageWidth)×\(entry.imageHeight)") }
        case "files": parts.append(entry.filePaths.count == 1 ? "1 item" : "\(entry.filePaths.count) items")
        default: if let stats = entry.stats { parts.append("\(stats.characters.formatted()) chars") }
        }
        if entry.copyCount > 1 { parts.append("×\(entry.copyCount)") }
        parts.append(entry.createdAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }

    static func host(of link: String) -> (host: String, rest: String)? {
        guard let url = URL(string: link), var host = url.host else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var rest = url.path == "/" ? "" : url.path
        if let query = url.query { rest += "?" + query }
        if let fragment = url.fragment { rest += "#" + fragment }
        return (host, rest.removingPercentEncoding ?? rest)
    }

    @MainActor
    static func parentFolder(of path: String) -> String {
        (((path as NSString).deletingLastPathComponent) as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - Content by column

private struct ClipContent: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let compact: Bool

    var body: some View {
        switch entry.clipCategory {
        case .text: TextContent(entry: entry, style: style, compact: compact)
        case .code: CodeContent(entry: entry, style: style, compact: compact)
        case .link: LinkContent(entry: entry, compact: compact)
        case .file: FileContent(entry: entry, compact: compact)
        case .media: MediaContent(entry: entry, style: style, compact: compact)
        case .color: ColorContent(entry: entry, style: style, compact: compact)
        }
    }
}

private struct TextContent: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let compact: Bool

    var body: some View {
        Text(snippet)
            .font(.system(size: 12.5))
            .foregroundStyle(Ink.primary)
            .lineLimit(compact ? 1 : (style == .grid ? 7 : 4))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var snippet: String { entry.text.map { String($0.prefix(360)) } ?? entry.preview }
}

private struct CodeContent: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !compact {
                HStack(spacing: 6) {
                    Text(CodeDetector.title(for: entry.language ?? "code"))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(WDStyle.accent.opacity(0.16)))
                        .foregroundStyle(WDStyle.accent)
                    if let lines = entry.stats?.lines, lines > 1 { Text("\(lines) lines").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary) }
                    Spacer(minLength: 0)
                }
            }
            Text(code)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(compact ? 1 : (style == .grid ? 9 : 5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(compact ? 0 : 7)
                .background { if !compact { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)) } }
        }
    }

    private var code: AttributedString {
        if compact { return AttributedString(entry.preview) }
        return CodeHighlighter.attributed(entry.text ?? entry.preview, language: entry.language ?? "code", limit: 700, key: entry.id.uuidString)
    }
}

private struct LinkContent: View {
    let entry: ClipboardEntry
    let compact: Bool

    var body: some View {
        let links = (entry.text ?? entry.preview).split(whereSeparator: \.isNewline).map(String.init)
        let parts = links.first.flatMap(ClipFormat.host(of:))
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "link")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(WDStyle.accent.opacity(0.16)))
                .foregroundStyle(WDStyle.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(parts?.host ?? entry.preview).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.primary).lineLimit(1)
                if let rest = parts?.rest, !rest.isEmpty, !compact {
                    Text(rest).font(.system(size: 11.5)).foregroundStyle(Ink.secondary).lineLimit(2).truncationMode(.middle)
                }
                if links.count > 1 { Text("+ \(links.count - 1) more link\(links.count == 2 ? "" : "s")").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary) }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct FileContent: View {
    let entry: ClipboardEntry
    let compact: Bool
    @State private var missing = false

    var body: some View {
        let paths = entry.filePaths
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                ForEach(Array(Array(paths.prefix(3).enumerated()).reversed()), id: \.offset) { index, path in
                    Image(nsImage: FileThumbnails.icon(for: path)).resizable().interpolation(.high)
                        .frame(width: compact ? 24 : 36, height: compact ? 24 : 36)
                        .offset(x: CGFloat(index) * 6, y: CGFloat(index) * -3)
                        .opacity(index == 0 ? 1 : 0.7)
                }
            }
            .frame(width: (compact ? 24 : 36) + (paths.count > 1 ? 12 : 0), height: compact ? 24 : 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.preview).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.primary).lineLimit(compact ? 1 : 2)
                if !compact {
                    Text(detail).font(.system(size: 11)).foregroundStyle(missing ? WDStyle.danger : Ink.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .task(id: paths) { missing = !paths.isEmpty && !FileManager.default.fileExists(atPath: paths[0]) }
    }

    private var detail: String {
        if missing { return "Missing from its folder" }
        let paths = entry.filePaths
        guard let first = paths.first else { return "" }
        let folder = ClipFormat.parentFolder(of: first)
        if paths.count > 1 { return "\(paths.count) items · \(folder)" }
        return (entry.mediaKind == "folder" ? "Folder · " : "") + folder
    }
}

/// A thumbnail for a media item: the picture in the history, or a preview of the file it stands for.
struct ClipThumbnail: View {
    let entry: ClipboardEntry
    let side: CGFloat
    @State private var loaded: NSImage?

    var body: some View {
        // The picture fills whatever frame it is given and is cut to it; a large screenshot must not size the card.
        Color.clear
            .overlay {
                if entry.kind == "image" {
                    if let image = Thumbnails.image(for: entry, side: side) { Image(nsImage: image).resizable().interpolation(.high).scaledToFill() } else { placeholder }
                } else if let image = loaded {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                } else if let path = entry.filePaths.first {
                    Image(nsImage: FileThumbnails.icon(for: path)).resizable().scaledToFit().padding(8)
                } else { placeholder }
            }
            .clipped()
        .task(id: entry.filePaths.first) {
            guard entry.kind == "files", let path = entry.filePaths.first else { return }
            loaded = await FileThumbnails.thumbnail(for: path, side: side)
        }
    }

    private var placeholder: some View { Image(systemName: "photo").font(.title3).foregroundStyle(WDStyle.tertiary) }
}

private struct MediaContent: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let compact: Bool

    var body: some View {
        if style == .grid && !compact {
            ClipThumbnail(entry: entry, side: 460)
                .frame(maxWidth: .infinity).frame(height: 112)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .bottomLeading) { badges.padding(5) }
        } else {
            HStack(spacing: 10) {
                ClipThumbnail(entry: entry, side: 200)
                    .frame(width: compact ? 28 : 54, height: compact ? 28 : 54)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.primary).lineLimit(1)
                    if !compact { Text(detail).font(.system(size: 11)).foregroundStyle(Ink.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if !compact { badges }
            }
        }
    }

    private var title: String {
        if entry.kind == "image" { return "Image" }
        return entry.preview
    }

    private var detail: String {
        if entry.kind == "image" {
            let size = entry.byteCount.formatted(.byteCount(style: .file))
            return entry.imageWidth > 0 ? "\(entry.imageWidth) × \(entry.imageHeight) · \(size)" : size
        }
        let kind = (entry.mediaKind ?? "media").capitalized
        return entry.filePaths.count > 1 ? "\(entry.filePaths.count) items · \(kind)" : kind
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if entry.mediaKind == "video" || entry.mediaKind == "audio" {
                Image(systemName: entry.mediaKind == "video" ? "play.fill" : "waveform").font(.system(size: 9, weight: .bold))
                    .padding(5).background(Circle().fill(.black.opacity(0.55))).foregroundStyle(.white)
            }
            if entry.filePaths.count > 1 {
                Text("\(entry.filePaths.count)").font(.system(size: 10, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.55))).foregroundStyle(.white)
            }
        }
    }
}

/// The swatch of a color item, with a checkerboard behind it so transparency shows.
struct ClipSwatch: View {
    let hex: String?
    var radius: CGFloat = 9

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let color = hex.flatMap(ColorParser.parse)
        ZStack {
            if let color, color.a < 1 { Checkerboard().clipShape(shape) }
            shape.fill(color.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b, opacity: $0.a) } ?? Color.gray.opacity(0.3))
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75))
    }

    private struct Checkerboard: View {
        var body: some View {
            Canvas { context, size in
                let cell: CGFloat = 6
                for row in 0..<Int(size.height / cell) + 1 {
                    for column in 0..<Int(size.width / cell) + 1 where (row + column) % 2 == 0 {
                        context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)), with: .color(.gray.opacity(0.35)))
                    }
                }
            }
            .background(Color.white)
        }
    }
}

private struct ColorContent: View {
    let entry: ClipboardEntry
    let style: ClipStyle
    let compact: Bool

    var body: some View {
        if style == .grid && !compact {
            VStack(alignment: .leading, spacing: 6) {
                ClipSwatch(hex: entry.colorHex).frame(height: 64)
                label
            }
        } else {
            HStack(spacing: 10) {
                ClipSwatch(hex: entry.colorHex, radius: compact ? 6 : 10).frame(width: compact ? 24 : 44, height: compact ? 24 : 44)
                label
                Spacer(minLength: 0)
            }
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.preview).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.primary).lineLimit(1)
            if !compact, let color = entry.colorHex.flatMap(ColorParser.parse) {
                let rgb = ColorFormat.rgb.string(for: color)
                Text(entry.preview.lowercased() == rgb ? ColorFormat.hsl.string(for: color) : rgb)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
        }
    }
}
