import AppKit
import FluenceData
import SwiftUI

/// The pane beside the list in the Tabs layout and the launcher: the selected item in full. Text is selectable, code
/// is highlighted, a color lists every format it can be pasted in, files list their paths, media shows large.
struct ClipDetail: View {
    let entry: ClipboardEntry?
    let model: ClipboardBrowserModel

    var body: some View {
        Group {
            if let entry {
                VStack(alignment: .leading, spacing: 10) {
                    header(entry)
                    body(for: entry)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    footer(entry)
                }
                .id(entry.id)
            } else {
                ThemedEmptyState(symbol: "doc.on.clipboard", message: "Select an item to see it here")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedCard(radius: 18)
    }

    // MARK: Header and footer

    private func header(_ entry: ClipboardEntry) -> some View {
        HStack(spacing: 8) {
            if let icon = AppIcons.icon(for: entry.sourceApp) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
            VStack(alignment: .leading, spacing: 0) {
                Text(SourceNames.name(for: entry.sourceApp).map { "Copied from \($0)" } ?? "Source app unknown")
                    .font(.callout.weight(.semibold))
                    .accessibilityIdentifier("clip-source")
                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened)
                     + (entry.copyCount > 1 ? " · copied \(entry.copyCount) times since \(entry.firstCopiedAt.formatted(date: .abbreviated, time: .omitted))" : ""))
                    .font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Label(entry.clipCategory == .code ? CodeDetector.title(for: entry.language ?? "code") : entry.clipCategory.title,
                  systemImage: entry.clipCategory.symbol)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(WDStyle.cardFill))
                .overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        }
    }

    private func footer(_ entry: ClipboardEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                switch entry.kind {
                case "image": Text("\(entry.imageWidth) × \(entry.imageHeight) pixels · \(entry.byteCount.formatted(.byteCount(style: .file)))")
                case "files": Text(entry.filePaths.count == 1 ? "1 item" : "\(entry.filePaths.count) items")
                default:
                    if let stats = entry.stats { Text(stats.summary + " · " + entry.byteCount.formatted(.byteCount(style: .file))) }
                }
            }
            .font(.caption).foregroundStyle(WDStyle.secondary)
            .accessibilityIdentifier("clip-stats")

            HStack(spacing: 6) {
                WDButton(title: "Copy", symbol: "doc.on.doc", id: "clip-detail-copy") { model.copy(entry) }
                WDButton(title: "Paste", symbol: "arrow.down.doc", prominent: true, id: "clip-detail-paste") { model.paste(entry) }
                WDButton(title: entry.isPinned ? "Unpin" : "Pin", symbol: entry.isPinned ? "pin.slash" : "pin", id: "clip-detail-pin") { model.togglePin(entry) }
                Spacer(minLength: 0)
                WDButton(title: "Delete", symbol: "trash", tint: WDStyle.danger, id: "clip-detail-delete") { model.delete(entry) }
            }
        }
    }

    // MARK: Body by column

    @ViewBuilder
    private func body(for entry: ClipboardEntry) -> some View {
        switch entry.clipCategory {
        case .text:
            ScrollView {
                Text(String((entry.text ?? "").prefix(40_000))).font(.system(.callout))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("clip-preview")
        case .code:
            ScrollView([.vertical, .horizontal]) {
                Text(CodeHighlighter.attributed(entry.text ?? "", language: entry.language ?? "code", limit: 30_000))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            .accessibilityIdentifier("clip-preview")
        case .link: LinkDetail(entry: entry)
        case .file: FileDetail(entry: entry)
        case .media: MediaDetail(entry: entry)
        case .color: ColorDetail(entry: entry, model: model)
        }
    }
}

private struct LinkDetail: View {
    let entry: ClipboardEntry

    var body: some View {
        let links = (entry.text ?? "").split(whereSeparator: \.isNewline).map(String.init)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(links.prefix(50).enumerated()), id: \.offset) { _, link in
                    let parts = ClipFormat.host(of: link)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(parts?.host ?? link).font(.title3.weight(.semibold))
                        Text(link).font(.system(size: 12, design: .monospaced)).foregroundStyle(WDStyle.secondary).textSelection(.enabled)
                    }
                }
                if entry.cleanedParams > 0 {
                    Label("\(entry.cleanedParams) tracking parameter\(entry.cleanedParams == 1 ? "" : "s") removed from this link", systemImage: "sparkles")
                        .font(.callout).foregroundStyle(WDStyle.good)
                }
                WDButton(title: "Open in Browser", symbol: "safari", id: "clip-detail-open") { ClipboardActions.open(entry) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("clip-preview")
    }
}

private struct FileDetail: View {
    let entry: ClipboardEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(entry.filePaths.prefix(300).enumerated()), id: \.offset) { _, path in FileRow(path: path) }
                }
            }
            .accessibilityIdentifier("clip-preview")
            HStack(spacing: 6) {
                WDButton(title: "Open", symbol: "arrow.up.forward.app", id: "clip-detail-open") { ClipboardActions.open(entry) }
                WDButton(title: "Show in Finder", symbol: "folder", id: "clip-detail-reveal") { ClipboardActions.reveal(entry) }
            }
        }
    }

    private struct FileRow: View {
        let path: String
        @State private var detail = ""

        var body: some View {
            HStack(spacing: 10) {
                Image(nsImage: FileThumbnails.icon(for: path)).resizable().frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text((path as NSString).lastPathComponent).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(detail.isEmpty ? ClipFormat.parentFolder(of: path) : detail + " · " + ClipFormat.parentFolder(of: path))
                        .font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .task(id: path) {
                var isDirectory = ObjCBool(false)
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { detail = "Missing"; return }
                if isDirectory.boolValue { detail = "Folder"; return }
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                detail = size.formatted(.byteCount(style: .file))
            }
        }
    }
}

private struct MediaDetail: View {
    let entry: ClipboardEntry
    @State private var image: NSImage?

    var body: some View {
        Group {
            if entry.kind == "image" {
                if let picture = Thumbnails.preview(for: entry) { Image(nsImage: picture).resizable().scaledToFit() } else { ProgressView() }
            } else if entry.filePaths.count > 1 {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        ForEach(Array(entry.filePaths.prefix(120).enumerated()), id: \.offset) { _, path in
                            VStack(spacing: 3) {
                                PathThumbnail(path: path, side: 220).frame(height: 90).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text((path as NSString).lastPathComponent).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            } else if let path = entry.filePaths.first {
                VStack(spacing: 6) {
                    if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(nsImage: FileThumbnails.icon(for: path)).resizable().scaledToFit().frame(width: 96, height: 96) }
                    Text((path as NSString).lastPathComponent).font(.callout.weight(.medium))
                }
                .task(id: path) { image = await FileThumbnails.thumbnail(for: path, side: 900) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("clip-preview")
    }

    private struct PathThumbnail: View {
        let path: String
        let side: CGFloat
        @State private var image: NSImage?

        var body: some View {
            ZStack {
                Color.primary.opacity(0.06)
                if let image { Image(nsImage: image).resizable().scaledToFill() } else { Image(nsImage: FileThumbnails.icon(for: path)).resizable().scaledToFit().padding(14) }
            }
            .task(id: path) { image = await FileThumbnails.thumbnail(for: path, side: side) }
        }
    }
}

/// A big swatch and the color in every format: choose one to copy it, paste it into the app in front, or make it the
/// format a plain Copy or Paste uses.
private struct ColorDetail: View {
    let entry: ClipboardEntry
    let model: ClipboardBrowserModel
    @State private var monitor = ClipboardMonitor.shared

    var body: some View {
        if let color = ColorParser.parse(entry.text ?? "") {
            VStack(alignment: .leading, spacing: 10) {
                ClipSwatch(hex: color.storageHex, radius: 14).frame(height: 96)
                    .accessibilityIdentifier("clip-swatch")
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(ColorFormat.Group.allCases, id: \.self) { group in
                            Text(group.rawValue.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8)
                                .foregroundStyle(WDStyle.tertiary).padding(.top, 6)
                            ForEach(ColorFormat.allCases.filter { $0.group == group }) { format in row(format, color) }
                        }
                    }
                }
                .accessibilityIdentifier("clip-preview")
            }
        } else {
            Text(entry.text ?? "").textSelection(.enabled)
        }
    }

    private func row(_ format: ColorFormat, _ color: ColorValue) -> some View {
        let isDefault = monitor.defaultColorFormat == format
        let value = format.string(for: color)
        return HStack(spacing: 8) {
            Text(format.title).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).frame(width: 118, alignment: .leading).lineLimit(1)
            Text(value).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            icon(isDefault ? "star.fill" : "star", label: isDefault ? "Default format" : "Make default format", tint: isDefault ? WDStyle.accent : nil, id: "default:" + format.rawValue) {
                monitor.defaultColorFormat = format
            }
            icon("arrow.down.doc", label: "Paste as \(format.title)", id: "paste:" + format.rawValue) { model.paste(entry, colorFormat: format) }
            icon("doc.on.doc", label: "Copy as \(format.title)", id: "copy:" + format.rawValue) { model.copy(entry, colorFormat: format) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isDefault ? WDStyle.accent.opacity(0.10) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.copy(entry, colorFormat: format) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(format.title)
        .accessibilityValue(value)
        .accessibilityIdentifier("clip-format:" + format.rawValue)
    }

    private func icon(_ symbol: String, label: String, tint: Color? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint ?? WDStyle.secondary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("clip-" + id)
    }
}
