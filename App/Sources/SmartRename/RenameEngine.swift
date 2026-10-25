import Foundation

// Smart Rename's pure logic: what a file is called after a pattern, find/replace and a case style have been applied,
// and which of the resulting names collide. Nothing here touches the disk except to ask whether a name is taken.

// MARK: - Settings

enum RenameCase: String, CaseIterable, Identifiable, Codable, Sendable {
    case asIs, lower, upper, title, kebab, snake
    var id: String { rawValue }
    var title: String {
        switch self {
        case .asIs: "As typed"
        case .lower: "lowercase"
        case .upper: "UPPERCASE"
        case .title: "Title Case"
        case .kebab: "kebab-case"
        case .snake: "snake_case"
        }
    }
}

enum RenameExtensionCase: String, CaseIterable, Identifiable, Codable, Sendable {
    case keep, lower, upper
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keep: "Keep"
        case .lower: "lowercase"
        case .upper: "UPPERCASE"
        }
    }
}

enum RenameSort: String, CaseIterable, Identifiable, Codable, Sendable {
    case added, name, created, modified, taken, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .added: "As added"
        case .name: "Name"
        case .created: "Date created"
        case .modified: "Date modified"
        case .taken: "Date taken"
        case .size: "Size"
        }
    }
}

struct RenameSettings: Equatable, Sendable, Codable {
    var pattern = "{name}"
    var find = ""
    var replace = ""
    var useRegex = false
    var matchCase = false
    var nameCase: RenameCase = .asIs
    var extensionCase: RenameExtensionCase = .keep
    var counterStart = 1
    var counterStep = 1
    /// Zero padding for a bare `{n}`.
    var counterDigits = 1
    var sort: RenameSort = .added
    /// A taken name gets " 2", " 3"… instead of blocking the row.
    var numberDuplicates = true

    static let maxPatternLength = 300
}

// MARK: - Files and metadata

/// What is known about one file, taken when it is added. Metadata that costs time (capture dates, OCR) arrives later.
struct RenameFile: Identifiable, Equatable, Sendable {
    var id: UUID
    var url: URL
    var isDirectory: Bool
    var created: Date?
    var modified: Date?
    var size: Int64
    /// Device and inode when the file was added; if they differ at rename time, the file was swapped out.
    var identity: FileIdentity?
    /// Why this file can't be renamed at all (system folder, read-only, …).
    var blocked: String?
    var meta = RenameMetadata()

    init(url: URL, id: UUID = UUID(), isDirectory: Bool = false, created: Date? = nil, modified: Date? = nil,
         size: Int64 = 0, identity: FileIdentity? = nil, blocked: String? = nil) {
        self.id = id; self.url = url; self.isDirectory = isDirectory; self.created = created
        self.modified = modified; self.size = size; self.identity = identity; self.blocked = blocked
    }

    var name: String { url.lastPathComponent }
    var folder: URL { url.deletingLastPathComponent() }
}

struct FileIdentity: Equatable, Codable, Sendable { var device: UInt64; var inode: UInt64 }

struct RenameMetadata: Equatable, Sendable {
    /// Capture date from EXIF (photos) or the container (videos, PDFs).
    var taken: Date?
    var make: String?
    var model: String?
    var lens: String?
    var width: Int?
    var height: Int?
    var title: String?
    var author: String?
    /// The best line of text found in the picture or first page, and all the text read.
    var ocrTitle: String?
    var ocrText: String?
    /// Metadata has been read (even if nothing was found).
    var loaded = false
    var ocrDone = false
}

// MARK: - Result rows

enum RenameStatus: Equatable, Sendable {
    case ready
    case unchanged
    case numbered
    case conflict(String)
    case problem(String)
    case excluded

    var willRename: Bool {
        switch self { case .ready, .numbered: true; default: false }
    }
}

struct RenameRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let file: RenameFile
    let newName: String
    let status: RenameStatus
    var oldName: String { file.name }
}

// MARK: - Tokens

enum RenameTokens {
    struct Info: Sendable {
        let token: String
        let insert: String
        let title: String
        let detail: String
    }

    static let all: [Info] = [
        Info(token: "name", insert: "{name}", title: "Original name", detail: "The file's current name without its extension"),
        Info(token: "n", insert: "{n:3}", title: "Counter", detail: "1, 2, 3… {n:3} pads to 001. Set start and step in Options"),
        Info(token: "date", insert: "{date:yyyy-MM-dd}", title: "Date", detail: "Date taken if the file has one, else created. Any format, like {date:yyyy-MM-dd HH.mm}"),
        Info(token: "taken", insert: "{taken:yyyy-MM-dd HH.mm.ss}", title: "Date taken", detail: "EXIF capture date of photos, creation date of videos"),
        Info(token: "created", insert: "{created:yyyy-MM-dd}", title: "Date created", detail: "When the file was created"),
        Info(token: "modified", insert: "{modified:yyyy-MM-dd}", title: "Date modified", detail: "When the file last changed"),
        Info(token: "now", insert: "{now:yyyy-MM-dd}", title: "Today", detail: "Today's date"),
        Info(token: "camera", insert: "{camera}", title: "Camera", detail: "Make and model, like Apple iPhone 15 Pro"),
        Info(token: "model", insert: "{model}", title: "Camera model", detail: "The model only"),
        Info(token: "make", insert: "{make}", title: "Camera make", detail: "The make only"),
        Info(token: "lens", insert: "{lens}", title: "Lens", detail: "The lens model"),
        Info(token: "size", insert: "{size}", title: "Dimensions", detail: "Pixels, like 4032x3024. {width} and {height} work too"),
        Info(token: "text", insert: "{text}", title: "Text in picture", detail: "The title-like line read from a scan or screenshot (OCR)"),
        Info(token: "words", insert: "{words:6}", title: "First words of text", detail: "The first words read from a scan or screenshot (OCR)"),
        Info(token: "title", insert: "{title}", title: "Document title", detail: "A PDF's title, when it has one"),
        Info(token: "author", insert: "{author}", title: "Document author", detail: "A PDF's author"),
        Info(token: "parent", insert: "{parent}", title: "Folder name", detail: "The name of the folder the file is in"),
        Info(token: "ext", insert: "{ext}", title: "Extension", detail: "The extension, without the dot (it is kept on the file anyway)"),
        Info(token: "count", insert: "{count}", title: "Number of files", detail: "How many files are in this batch"),
    ]

    static let known = Set(all.map(\.token) + ["width", "height", "year", "month", "day"])

    static func needsOCR(_ pattern: String) -> Bool {
        pattern.contains("{text") || pattern.contains("{words")
    }

    static func needsMetadata(_ pattern: String) -> Bool {
        ["{date", "{taken", "{camera", "{model", "{make", "{lens", "{size", "{width", "{height", "{title", "{author", "{year", "{month", "{day"]
            .contains { pattern.contains($0) }
    }

    /// Tokens in the pattern the engine doesn't know, for a gentle warning.
    static func unknown(in pattern: String) -> [String] {
        var found: [String] = []
        for part in scan(pattern) {
            if case .token(let name, _) = part, !known.contains(name) { found.append(name) }
        }
        return found
    }

    enum Part: Equatable { case literal(String), token(String, String?) }

    /// Splits "IMG {n:3} {date:yyyy}" into literals and tokens. A `{` with no closing `}` stays literal.
    static func scan(_ pattern: String) -> [Part] {
        var parts: [Part] = []
        var literal = ""
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let ch = pattern[index]
            if ch == "{", let close = pattern[index...].firstIndex(of: "}") {
                let inside = String(pattern[pattern.index(after: index)..<close])
                if !inside.isEmpty, !inside.contains("{") {
                    if !literal.isEmpty { parts.append(.literal(literal)); literal = "" }
                    if let colon = inside.firstIndex(of: ":") {
                        parts.append(.token(String(inside[..<colon]).lowercased(), String(inside[inside.index(after: colon)...])))
                    } else {
                        parts.append(.token(inside.lowercased(), nil))
                    }
                    index = pattern.index(after: close)
                    continue
                }
            }
            literal.append(ch)
            index = pattern.index(after: index)
        }
        if !literal.isEmpty { parts.append(.literal(literal)) }
        return parts
    }
}

// MARK: - Planner

enum RenamePlanner {
    /// Why a name can't be built for a file; the row shows it and is skipped.
    private struct Missing: Error { let what: String }

    enum SettingsProblem: Equatable, Sendable {
        case badRegex(String)
        case patternTooLong
        case emptyPattern
        var message: String {
            switch self {
            case .badRegex(let why): "The find pattern isn't a valid regular expression: \(why)"
            case .patternTooLong: "The pattern is too long."
            case .emptyPattern: "Type a pattern, like {name} or {date} {n:2}."
            }
        }
    }

    static func problem(in settings: RenameSettings) -> SettingsProblem? {
        if settings.pattern.trimmingCharacters(in: .whitespaces).isEmpty { return .emptyPattern }
        if settings.pattern.count > RenameSettings.maxPatternLength { return .patternTooLong }
        if settings.useRegex, !settings.find.isEmpty {
            do { _ = try NSRegularExpression(pattern: settings.find, options: settings.matchCase ? [] : [.caseInsensitive]) }
            catch { return .badRegex(error.localizedDescription) }
        }
        return nil
    }

    /// Orders files for counters: the user's sort, with natural number ordering for names.
    static func sorted(_ files: [RenameFile], by sort: RenameSort) -> [RenameFile] {
        switch sort {
        case .added: return files
        case .name:
            return files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .created:
            return files.sorted { ($0.created ?? .distantPast, $0.name) < ($1.created ?? .distantPast, $1.name) }
        case .modified:
            return files.sorted { ($0.modified ?? .distantPast, $0.name) < ($1.modified ?? .distantPast, $1.name) }
        case .taken:
            return files.sorted { ($0.meta.taken ?? $0.created ?? .distantPast, $0.name) < ($1.meta.taken ?? $1.created ?? .distantPast, $1.name) }
        case .size:
            return files.sorted { ($0.size, $0.name) < ($1.size, $1.name) }
        }
    }

    /// Builds the before/after rows. `excluded` rows keep their name and take no part in conflict checks.
    /// `exists` answers whether a path is taken on disk (injected so tests can run without touching it).
    static func plan(files: [RenameFile], settings: RenameSettings, excluded: Set<UUID>, now: Date = Date(),
                     deadline: Date = Date().addingTimeInterval(1.5),
                     exists: (String) -> Bool = { (try? FileManager.default.attributesOfItem(atPath: $0)) != nil }) -> [RenameRow] {
        let ordered = sorted(files, by: settings.sort)
        let total = ordered.count
        let regex = compiledRegex(settings)

        // First pass: the name each file wants.
        struct Draft { var file: RenameFile; var name: String; var status: RenameStatus }
        var drafts: [Draft] = []
        var counter = settings.counterStart
        for file in ordered {
            if excluded.contains(file.id) {
                drafts.append(Draft(file: file, name: file.name, status: .excluded))
                continue
            }
            if let blocked = file.blocked {
                drafts.append(Draft(file: file, name: file.name, status: .problem(blocked)))
                continue
            }
            do {
                let name = try build(file: file, settings: settings, regex: regex, counter: counter, total: total, now: now, deadline: deadline)
                counter += settings.counterStep
                drafts.append(Draft(file: file, name: name, status: name == file.name ? .unchanged : .ready))
            } catch let missing as Missing {
                drafts.append(Draft(file: file, name: file.name, status: .problem(missing.what)))
            } catch {
                drafts.append(Draft(file: file, name: file.name, status: .problem("Couldn't build a name")))
            }
        }

        // Second pass: collisions. Files that will move away free their old names.
        func key(_ folder: URL, _ name: String) -> String {
            (folder.standardizedFileURL.path + "/" + name).precomposedStringWithCanonicalMapping.lowercased()
        }
        var vacated = Set<String>()
        for d in drafts where d.status == .ready { vacated.insert(key(d.file.folder, d.file.name)) }
        var taken = Set<String>()
        // Names kept by files that aren't moving (unchanged, excluded, problem) are claimed first.
        for d in drafts {
            switch d.status {
            case .ready: break
            default: taken.insert(key(d.file.folder, d.file.name))
            }
        }
        var rows: [RenameRow] = []
        for var d in drafts {
            if d.status == .ready {
                let folder = d.file.folder
                let ext = d.file.url.pathExtension
                func occupied(_ candidate: String) -> Bool {
                    let k = key(folder, candidate)
                    if taken.contains(k) { return true }
                    // On disk and not about to be vacated by this batch.
                    return exists(folder.appendingPathComponent(candidate).path) && !vacated.contains(k)
                }
                if occupied(d.name) {
                    let base = ext.isEmpty ? d.name : String(d.name.dropLast(ext.count + 1))
                    if settings.numberDuplicates {
                        var n = 2
                        var candidate = d.name
                        repeat {
                            let stem = RenamePlanner.clamp(stem: "\(base) \(n)", ext: ext)
                            candidate = ext.isEmpty ? stem : "\(stem).\(ext)"
                            n += 1
                        } while occupied(candidate) && n < 10_000
                        d.name = candidate
                        d.status = .numbered
                    } else {
                        let onDisk = exists(folder.appendingPathComponent(d.name).path) && !vacated.contains(key(folder, d.name))
                        d.status = .conflict(onDisk ? "A file with this name already exists" : "Another file in this batch gets the same name")
                    }
                }
                if d.status.willRename { taken.insert(key(folder, d.name)) }
                else if case .conflict = d.status { d.name = d.file.name }
            }
            rows.append(RenameRow(id: d.file.id, file: d.file, newName: d.name, status: d.status))
        }
        return rows
    }

    // MARK: Building one name

    private static func compiledRegex(_ settings: RenameSettings) -> NSRegularExpression? {
        guard settings.useRegex, !settings.find.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: settings.find, options: settings.matchCase ? [] : [.caseInsensitive])
    }

    private static func build(file: RenameFile, settings: RenameSettings, regex: NSRegularExpression?, counter: Int,
                              total: Int, now: Date, deadline: Date) throws -> String {
        let url = file.url
        let originalExt = file.isDirectory ? "" : url.pathExtension
        let stem = originalExt.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(originalExt.count + 1))

        var result = ""
        for part in RenameTokens.scan(settings.pattern) {
            switch part {
            case .literal(let text): result += text
            case .token(let name, let argument):
                result += try expand(name, argument, file: file, stem: stem, ext: originalExt, counter: counter, total: total, settings: settings, now: now)
            }
        }

        // Find and replace.
        if !settings.find.isEmpty {
            if let regex {
                result = try regexReplace(regex, in: result, with: settings.replace, deadline: deadline)
            } else if !settings.useRegex {
                result = result.replacingOccurrences(of: settings.find, with: settings.replace,
                                                     options: settings.matchCase ? [] : [.caseInsensitive])
            }
        }

        result = applyCase(settings.nameCase, to: result)
        var ext = originalExt
        switch settings.extensionCase {
        case .keep: break
        case .lower: ext = ext.lowercased()
        case .upper: ext = ext.uppercased()
        }
        let cleaned = sanitize(result, hidden: stem.hasPrefix("."))
        guard !cleaned.isEmpty else { throw Missing(what: "The name would be empty") }
        let clamped = clamp(stem: cleaned, ext: ext)
        return ext.isEmpty ? clamped : clamped + "." + ext
    }

    private static func expand(_ token: String, _ argument: String?, file: RenameFile, stem: String, ext: String,
                               counter: Int, total: Int, settings: RenameSettings, now: Date) throws -> String {
        switch token {
        case "name": return stem
        case "ext": return ext
        case "parent": return file.folder.lastPathComponent
        case "count": return String(total)
        case "n", "counter", "#":
            let width = argument.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? settings.counterDigits
            let text = String(abs(counter))
            let padded = String(repeating: "0", count: max(0, min(width, 12) - text.count)) + text
            return counter < 0 ? "-" + padded : padded
        case "date", "taken", "created", "modified", "now", "year", "month", "day":
            let date: Date?
            switch token {
            case "taken": date = file.meta.taken
            case "created": date = file.created
            case "modified": date = file.modified
            case "now": date = now
            default: date = file.meta.taken ?? file.created
            }
            guard let date else {
                throw Missing(what: token == "taken" ? "No capture date in this file" : "No date available")
            }
            let format: String
            switch token {
            case "year": format = "yyyy"
            case "month": format = "MM"
            case "day": format = "dd"
            default: format = (argument?.isEmpty == false ? argument! : "yyyy-MM-dd")
            }
            return formatDate(date, format: format)
        case "camera":
            guard let name = cameraName(file.meta) else { throw Missing(what: "No camera information") }
            return name
        case "make":
            guard let make = file.meta.make, !make.isEmpty else { throw Missing(what: "No camera make") }
            return make
        case "model":
            guard let model = file.meta.model, !model.isEmpty else { throw Missing(what: "No camera model") }
            return model
        case "lens":
            guard let lens = file.meta.lens, !lens.isEmpty else { throw Missing(what: "No lens information") }
            return lens
        case "width", "height", "size":
            guard let w = file.meta.width, let h = file.meta.height else { throw Missing(what: "No dimensions") }
            return token == "width" ? String(w) : (token == "height" ? String(h) : "\(w)x\(h)")
        case "title":
            guard let title = file.meta.title, !title.isEmpty else { throw Missing(what: "No document title") }
            return title
        case "author":
            guard let author = file.meta.author, !author.isEmpty else { throw Missing(what: "No document author") }
            return author
        case "text":
            guard file.meta.ocrDone else { throw Missing(what: "Reading text…") }
            guard let text = file.meta.ocrTitle, !text.isEmpty else { throw Missing(what: "No text found") }
            return text
        case "words":
            guard file.meta.ocrDone else { throw Missing(what: "Reading text…") }
            let count = max(1, min(argument.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 5, 30))
            let words = (file.meta.ocrText ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(count)
            guard !words.isEmpty else { throw Missing(what: "No text found") }
            return words.joined(separator: " ")
        default:
            // An unknown token stays as typed, so a typo shows up in the preview instead of vanishing.
            return "{" + token + (argument.map { ":" + $0 } ?? "") + "}"
        }
    }

    static func cameraName(_ meta: RenameMetadata) -> String? {
        let make = meta.make?.trimmingCharacters(in: .whitespaces) ?? ""
        let model = meta.model?.trimmingCharacters(in: .whitespaces) ?? ""
        if make.isEmpty && model.isEmpty { return nil }
        if make.isEmpty { return model }
        if model.isEmpty { return make }
        return model.lowercased().hasPrefix(make.lowercased()) ? model : make + " " + model
    }

    static func formatDate(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        // Only the pattern letters DateFormatter understands are used; anything else is a literal.
        formatter.dateFormat = String(format.prefix(60))
        return formatter.string(from: date)
    }

    // MARK: Regex with a time limit

    private static func regexReplace(_ regex: NSRegularExpression, in text: String, with template: String, deadline: Date) throws -> String {
        let whole = NSRange(text.startIndex..., in: text)
        var matches: [NSTextCheckingResult] = []
        var timedOut = false
        // `.reportProgress` calls back during long matches, so a pattern like (a+)+$ can be stopped.
        regex.enumerateMatches(in: text, options: [.reportProgress], range: whole) { match, flags, stop in
            if Date() > deadline { timedOut = true; stop.pointee = true; return }
            if flags.contains(.progress) { return }
            if let match { matches.append(match) }
        }
        if timedOut { throw Missing(what: "The find pattern is too slow on this name") }
        guard !matches.isEmpty else { return text }
        var output = ""
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            output += text[cursor..<range.lowerBound]
            output += regex.replacementString(for: match, in: text, offset: 0, template: template)
            cursor = range.upperBound
        }
        output += text[cursor...]
        return output
    }

    // MARK: Case

    static func applyCase(_ style: RenameCase, to text: String) -> String {
        switch style {
        case .asIs: return text
        case .lower: return text.lowercased()
        case .upper: return text.uppercased()
        case .title:
            var out = ""
            var startOfWord = true
            for ch in text.lowercased() {
                if ch.isLetter || ch.isNumber {
                    out += startOfWord ? String(ch).uppercased() : String(ch)
                    startOfWord = false
                } else {
                    out.append(ch)
                    startOfWord = !(ch == "'" || ch == "’")
                }
            }
            return out
        case .kebab: return joinWords(text, with: "-")
        case .snake: return joinWords(text, with: "_")
        }
    }

    private static func joinWords(_ text: String, with separator: String) -> String {
        var words: [String] = []
        var current = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "." { current.append(ch) }
            else if !current.isEmpty { words.append(current); current = "" }
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: separator)
    }

    // MARK: Clean-up

    /// Makes `text` safe as a file name: no separators or control characters, no leading dot (unless the file
    /// was already hidden), no surrounding spaces, and in the composed Unicode form macOS shows.
    static func sanitize(_ text: String, hidden: Bool) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if scalar == "/" || scalar == ":" { out.unicodeScalars.append("-"); continue }
            if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) { continue }
            if scalar.value == 0x2028 || scalar.value == 0x2029 { continue }
            out.unicodeScalars.append(scalar)
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hidden { while out.hasPrefix(".") { out.removeFirst() } }
        out = out.trimmingCharacters(in: .whitespaces)
        if out == "." || out == ".." { return "" }
        return out.precomposedStringWithCanonicalMapping
    }

    /// Keeps the whole name within the 255 bytes a file name can have, cutting the stem on a character boundary.
    static func clamp(stem: String, ext: String) -> String {
        let reserve = ext.isEmpty ? 0 : ext.utf8.count + 1
        let limit = 255 - reserve
        guard stem.utf8.count > limit else { return stem }
        var out = ""
        var bytes = 0
        for ch in stem {
            let n = String(ch).utf8.count
            if bytes + n > limit { break }
            out.append(ch)
            bytes += n
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
