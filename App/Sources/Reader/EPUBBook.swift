import Foundation

struct EPUBChapter: Identifiable, Sendable {
    var index: Int
    var path: String
    var size: Int
    var id: Int { index }
}

struct EPUBTOCItem: Identifiable, Sendable {
    var id = UUID()
    var title: String
    var path: String
    var fragment: String?
    var level: Int
}

/// An EPUB opened for reading: its metadata, reading order and table of contents.
final class EPUBBook: @unchecked Sendable {
    let archive: ZipArchive
    let title: String
    let author: String?
    let language: String?
    let opfPath: String
    let chapters: [EPUBChapter]
    let toc: [EPUBTOCItem]
    let coverPath: String?
    let mediaTypes: [String: String]
    let totalSize: Int
    let rightToLeft: Bool

    init(url: URL) throws {
        let zip = try ZipArchive(url: url)
        archive = zip
        guard zip.has("META-INF/container.xml") else { throw ZipError(message: "This isn't an EPUB (no META-INF/container.xml).") }
        let container = try Self.xml(try zip.read("META-INF/container.xml", maxSize: 1_000_000))
        guard let rootfile = (try? container.nodes(forXPath: "//*[local-name()='rootfile']/@full-path"))?.first?.stringValue,
              let opf = ZipArchive.resolve(rootfile, relativeTo: ""), zip.has(opf) else { throw ZipError(message: "The book's package file is missing.") }
        opfPath = opf
        let base = ZipArchive.directory(of: opf)
        let doc = try Self.xml(try zip.read(opf, maxSize: 16_000_000))
        func text(_ xpath: String) -> String? {
            (try? doc.nodes(forXPath: xpath))?.first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        title = text("//*[local-name()='metadata']/*[local-name()='title']") ?? url.deletingPathExtension().lastPathComponent
        author = text("//*[local-name()='metadata']/*[local-name()='creator']")
        language = text("//*[local-name()='metadata']/*[local-name()='language']")

        struct Item { var id: String; var path: String; var type: String; var properties: String }
        var manifest: [String: Item] = [:]
        var types: [String: String] = [:]
        for node in (try? doc.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")) ?? [] {
            guard let el = node as? XMLElement, let id = el.attribute(forName: "id")?.stringValue, let href = el.attribute(forName: "href")?.stringValue,
                  let path = ZipArchive.resolve(href, relativeTo: base) else { continue }
            let type = el.attribute(forName: "media-type")?.stringValue ?? ""
            manifest[id] = Item(id: id, path: path, type: type, properties: el.attribute(forName: "properties")?.stringValue ?? "")
            types[path] = type
        }
        mediaTypes = types

        var spineItems: [EPUBChapter] = []
        for node in (try? doc.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']")) ?? [] {
            guard let el = node as? XMLElement, let idref = el.attribute(forName: "idref")?.stringValue, let item = manifest[idref] else { continue }
            if el.attribute(forName: "linear")?.stringValue == "no" { continue }
            guard let entry = zip.entry(item.path), !entry.isDirectory else { continue }
            spineItems.append(EPUBChapter(index: spineItems.count, path: entry.name, size: Int(min(entry.size, UInt64(Int32.max)))))
        }
        guard !spineItems.isEmpty else { throw ZipError(message: "This EPUB has no readable chapters.") }
        chapters = spineItems
        totalSize = max(1, spineItems.reduce(0) { $0 + max($1.size, 1) })
        rightToLeft = ((try? doc.nodes(forXPath: "//*[local-name()='spine']/@page-progression-direction"))?.first?.stringValue) == "rtl"

        // Cover: EPUB 3 marks the item, EPUB 2 names it in a <meta name="cover">.
        var cover: String?
        if let item = manifest.values.first(where: { $0.properties.split(separator: " ").contains("cover-image") }) { cover = item.path }
        else if let id = (try? doc.nodes(forXPath: "//*[local-name()='meta'][@name='cover']/@content"))?.first?.stringValue, let item = manifest[id] { cover = item.path }
        else if let item = manifest.values.first(where: { $0.type.hasPrefix("image/") && $0.id.lowercased().contains("cover") }) { cover = item.path }
        coverPath = cover

        // Table of contents: the EPUB 3 nav document, else the EPUB 2 NCX, else the reading order itself.
        var items: [EPUBTOCItem] = []
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }), let navData = try? zip.read(nav.path, maxSize: 8_000_000) {
            items = Self.parseNav(navData, base: ZipArchive.directory(of: nav.path))
        }
        if items.isEmpty, let ncxID = (try? doc.nodes(forXPath: "//*[local-name()='spine']/@toc"))?.first?.stringValue, let ncx = manifest[ncxID], let ncxData = try? zip.read(ncx.path, maxSize: 8_000_000) {
            items = Self.parseNCX(ncxData, base: ZipArchive.directory(of: ncx.path))
        }
        if items.isEmpty {
            items = spineItems.map { EPUBTOCItem(title: "Section \($0.index + 1)", path: $0.path, fragment: nil, level: 0) }
        }
        toc = items
    }

    static func xml(_ data: Data) throws -> XMLDocument {
        if let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) { return doc }
        return try HTMLQuery.parse(data, isXML: false)
    }

    private static func parseNav(_ data: Data, base: String) -> [EPUBTOCItem] {
        guard let doc = try? xml(data) else { return [] }
        let navs = (try? doc.nodes(forXPath: "//*[local-name()='nav']")) ?? []
        guard let nav = navs.compactMap({ $0 as? XMLElement }).first(where: { el in
            el.attributes?.contains { ($0.name ?? "").hasSuffix("type") && ($0.stringValue ?? "").contains("toc") } == true
        }) ?? navs.first as? XMLElement else { return [] }
        var out: [EPUBTOCItem] = []
        func walk(_ node: XMLNode, level: Int) {
            for child in node.children ?? [] {
                guard let el = child as? XMLElement else { continue }
                switch (el.localName ?? el.name ?? "").lowercased() {
                case "ol", "ul": walk(el, level: level)
                case "li":
                    for part in el.children ?? [] {
                        guard let pe = part as? XMLElement else { continue }
                        let name = (pe.localName ?? pe.name ?? "").lowercased()
                        if name == "a", let href = pe.attribute(forName: "href")?.stringValue, let path = ZipArchive.resolve(href, relativeTo: base) {
                            let frag = href.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                            let label = HTMLQuery.normalize(pe.stringValue ?? "")
                            out.append(EPUBTOCItem(title: label.isEmpty ? path : label, path: path, fragment: frag, level: level))
                        } else if name == "ol" || name == "ul" { walk(pe, level: level + 1) }
                    }
                default: break
                }
            }
        }
        walk(nav, level: 0)
        return out
    }

    private static func parseNCX(_ data: Data, base: String) -> [EPUBTOCItem] {
        guard let doc = try? xml(data) else { return [] }
        var out: [EPUBTOCItem] = []
        func walk(_ node: XMLNode, level: Int) {
            for child in node.children ?? [] {
                guard let el = child as? XMLElement, (el.localName ?? el.name) == "navPoint" else { continue }
                let label = HTMLQuery.normalize(((try? el.nodes(forXPath: "./*[local-name()='navLabel']/*[local-name()='text']"))?.first?.stringValue) ?? "")
                if let src = (try? el.nodes(forXPath: "./*[local-name()='content']/@src"))?.first?.stringValue, let path = ZipArchive.resolve(src, relativeTo: base) {
                    let frag = src.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                    out.append(EPUBTOCItem(title: label.isEmpty ? path : label, path: path, fragment: frag, level: level))
                }
                walk(el, level: level + 1)
            }
        }
        if let map = (try? doc.nodes(forXPath: "//*[local-name()='navMap']"))?.first { walk(map, level: 0) }
        return out
    }

    func chapterIndex(forPath path: String) -> Int? {
        chapters.first { $0.path == path || $0.path.lowercased() == path.lowercased() }?.index
    }

    /// Where the chapter starts in the whole book, as a fraction (chapters are weighted by size).
    func fraction(chapter: Int, within: Double) -> Double {
        guard chapters.indices.contains(chapter) else { return 0 }
        let before = chapters[..<chapter].reduce(0) { $0 + max($1.size, 1) }
        return min(1, max(0, (Double(before) + within * Double(max(chapters[chapter].size, 1))) / Double(totalSize)))
    }

    func position(forFraction f: Double) -> (chapter: Int, within: Double) {
        var target = f * Double(totalSize)
        for c in chapters {
            let size = Double(max(c.size, 1))
            if target < size { return (c.index, target / size) }
            target -= size
        }
        return (chapters.count - 1, 1)
    }

    func mime(for path: String) -> String {
        if let t = mediaTypes[path], !t.isEmpty {
            return t == "application/xhtml+xml" ? "text/html" : t
        }
        switch (path as NSString).pathExtension.lowercased() {
        case "xhtml", "html", "htm": return "text/html"
        case "css": return "text/css"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    /// Words in each chapter, for progress and reading-time estimates. Reads every chapter, so call it off the main thread.
    func wordCounts() -> [Int] {
        chapters.map { chapter in
            var n = 0
            let text = plainText(chapter: chapter.index)
            text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in n += 1 }
            return n
        }
    }

    /// The text of a footnote target (an element with the given id) in a chapter, for a popup.
    func noteText(path: String, fragment: String?) -> String? {
        guard let fragment, !fragment.isEmpty, let data = try? archive.read(path, maxSize: 16_000_000) else { return nil }
        let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let doc = try? HTMLQuery.parse(Data(("<meta charset=\"utf-8\">" + html).utf8), isXML: false)
        let escaped = fragment.replacingOccurrences(of: "'", with: "")
        guard let node = (try? doc?.nodes(forXPath: "//*[@id='\(escaped)']"))?.first else { return nil }
        var text = HTMLQuery.normalize(node.stringValue ?? "")
        // A bare note number: take the paragraph that holds it.
        if text.count < 4, let parent = node.parent { text = HTMLQuery.normalize(parent.stringValue ?? "") }
        return text.isEmpty ? nil : String(text.prefix(900))
    }

    /// Plain text of a chapter, for searching.
    func plainText(chapter: Int) -> String {
        guard chapters.indices.contains(chapter), let data = try? archive.read(chapters[chapter].path, maxSize: 16_000_000) else { return "" }
        let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return (try? HTMLQuery.extract(text: html, selector: nil).text) ?? ""
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
