import AppKit
import SwiftUI

/// Colors the code in the clipboard's Code column. A small scanner (strings, comments, numbers, keywords, types,
/// calls, tags), all on the device, with one palette that follows light and dark mode.
@MainActor
enum CodeHighlighter {
    private enum Kind { case plain, keyword, string, comment, number, type, call, attribute, tag }

    private static func color(_ kind: Kind) -> Color? {
        switch kind {
        case .plain: nil
        case .keyword: Color(light: 0x9B2393, dark: 0xFC5FA3)
        case .string: Color(light: 0xC41A16, dark: 0xFC6A5D)
        case .comment: Color(light: 0x6C7986, dark: 0x7F8C98)
        case .number: Color(light: 0x1C00CF, dark: 0xD0BF69)
        case .type: Color(light: 0x0B4F79, dark: 0x5DD8FF)
        case .call: Color(light: 0x326D74, dark: 0x67B7A4)
        case .attribute: Color(light: 0x815F03, dark: 0xFD8F3F)
        case .tag: Color(light: 0x9B2393, dark: 0xFC5FA3)
        }
    }

    private struct Profile {
        var keywords: Set<String>
        var lineComments: [String] = ["//"]
        var blockComment: (String, String)? = ("/*", "*/")
        var quotes: Set<Character> = ["\"", "'", "`"]
        var markup = false
        var css = false
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    private static let cLike = "if else for while do switch case break continue return default struct enum class union typedef static const void int char float double long short unsigned signed sizeof goto extern volatile inline"
    private static func profile(for language: String) -> Profile {
        switch language {
        case "swift":
            Profile(keywords: words("func let var if else guard return struct class enum protocol extension import for in while repeat switch case default break continue private public internal fileprivate static final override init deinit self Self super nil true false try catch throw throws async await actor some any where as is inout lazy weak unowned mutating nonisolated typealias associatedtype subscript defer do open"))
        case "javascript", "typescript":
            Profile(keywords: words("const let var function return if else for while do switch case break continue default new delete typeof instanceof void this class extends super import export from as async await yield try catch finally throw null undefined true false in of static get set interface type enum implements public private protected readonly abstract namespace declare keyof"))
        case "python":
            Profile(keywords: words("def class return if elif else for while in not and or is import from as with try except finally raise pass break continue lambda yield global nonlocal assert del None True False async await self"),
                    lineComments: ["#"], blockComment: nil)
        case "shell":
            Profile(keywords: words("if then else elif fi for while do done case esac in function return export local source alias unset echo cd sudo exit"), lineComments: ["#"], blockComment: nil)
        case "sql":
            Profile(keywords: words("select from where and or not in is null like insert into values update set delete create table index view drop alter add join inner left right outer on group by order having limit offset as distinct union all case when then else end primary key foreign references default unique count sum avg min max asc desc between exists"), lineComments: ["--"], blockComment: ("/*", "*/"))
        case "json":
            Profile(keywords: words("true false null"), lineComments: [], blockComment: nil, quotes: ["\""])
        case "html", "xml":
            Profile(keywords: [], lineComments: [], blockComment: ("<!--", "-->"), markup: true)
        case "css":
            Profile(keywords: words("important inherit initial auto none block flex grid inline absolute relative fixed solid"), lineComments: [], css: true)
        case "go":
            Profile(keywords: words("func package import var const type struct interface map chan go defer return if else for range switch case default break continue select nil true false fallthrough"))
        case "rust":
            Profile(keywords: words("fn let mut pub struct enum impl trait use mod crate self Self super if else match for while loop return break continue as in ref move async await dyn where const static unsafe true false type"))
        case "ruby":
            Profile(keywords: words("def end class module if elsif else unless while until for in do return yield begin rescue ensure raise require include extend self nil true false and or not then case when puts attr_accessor attr_reader attr_writer"), lineComments: ["#"], blockComment: nil)
        case "php":
            Profile(keywords: words("function return if else elseif foreach for while echo class new public private protected static use namespace try catch throw null true false as extends implements"), lineComments: ["//", "#"])
        case "java", "kotlin":
            Profile(keywords: words("public private protected static final class interface extends implements new return if else for while do switch case break continue default try catch finally throw throws import package void int long double float boolean char byte short null true false this super abstract synchronized fun val var when object data override open internal is as in"))
        case "c", "cpp":
            Profile(keywords: words(cLike + " class namespace template typename public private protected virtual new delete this nullptr using auto bool true false try catch throw include define"))
        default:
            Profile(keywords: words(cLike + " func function def let var fn new null nil true false import from"), lineComments: ["//", "#"])
        }
    }

    private final class Box { let value: AttributedString; init(_ value: AttributedString) { self.value = value } }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 150
        return cache
    }()

    static func releaseAll() { cache.removeAllObjects() }

    /// The text colored for `language`, cut at `limit` characters. Results are kept for the cards on screen only.
    static func attributed(_ code: String, language: String, limit: Int, key: String? = nil) -> AttributedString {
        let cacheKey = key.map { "\($0)-\(limit)" as NSString }
        if let cacheKey, let hit = cache.object(forKey: cacheKey) { return hit.value }
        let clipped = code.count > limit ? String(code.prefix(limit)) + "…" : code
        let result = highlight(clipped, profile: profile(for: language))
        if let cacheKey { cache.setObject(Box(result), forKey: cacheKey) }
        return result
    }

    private static func highlight(_ code: String, profile p: Profile) -> AttributedString {
        let s = Array(code.unicodeScalars)
        var runs: [(Kind, String.UnicodeScalarView)] = []
        var current = String.UnicodeScalarView()
        var currentKind = Kind.plain
        func emit(_ kind: Kind, _ scalars: ArraySlice<Unicode.Scalar>) {
            guard !scalars.isEmpty else { return }
            if kind != currentKind { if !current.isEmpty { runs.append((currentKind, current)); current = .init() }; currentKind = kind }
            current.append(contentsOf: scalars)
        }
        func matches(_ token: String, at i: Int) -> Bool {
            var j = i
            for u in token.unicodeScalars { guard j < s.count, s[j] == u else { return false }; j += 1 }
            return true
        }
        func isIdentStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c == "$" || c == "@" || c == "#" || CharacterSet.letters.contains(c) }
        func isIdent(_ c: Unicode.Scalar) -> Bool { c == "_" || c == "$" || CharacterSet.alphanumerics.contains(c) }
        func nextNonSpace(_ from: Int) -> Unicode.Scalar? {
            var j = from
            while j < s.count, s[j] == " " || s[j] == "\t" { j += 1 }
            return j < s.count ? s[j] : nil
        }

        var i = 0
        var inTag = false
        while i < s.count {
            let c = s[i]
            if p.markup, !inTag, c == "<" {
                if let block = p.blockComment, matches(block.0, at: i) {
                    var j = i + block.0.unicodeScalars.count
                    while j < s.count, !matches(block.1, at: j) { j += 1 }
                    j = min(j + block.1.unicodeScalars.count, s.count)
                    emit(.comment, s[i..<j]); i = j; continue
                }
                var j = i + 1
                if j < s.count, s[j] == "/" || s[j] == "!" || s[j] == "?" { j += 1 }
                while j < s.count, isIdent(s[j]) || s[j] == "-" || s[j] == ":" { j += 1 }
                emit(.tag, s[i..<j]); i = j; inTag = true; continue
            }
            if inTag {
                if c == ">" || (c == "/" && i + 1 < s.count && s[i + 1] == ">") {
                    let end = c == "/" ? i + 2 : i + 1
                    emit(.tag, s[i..<end]); i = end; inTag = false; continue
                }
                if c == "\"" || c == "'" {
                    var j = i + 1
                    while j < s.count, s[j] != c { j += 1 }
                    j = min(j + 1, s.count)
                    emit(.string, s[i..<j]); i = j; continue
                }
                if isIdentStart(c) {
                    var j = i + 1
                    while j < s.count, isIdent(s[j]) || s[j] == "-" || s[j] == ":" { j += 1 }
                    emit(.attribute, s[i..<j]); i = j; continue
                }
                emit(.plain, s[i..<(i + 1)]); i += 1; continue
            }
            if c == "\n" || c == " " || c == "\t" || c == "\r" { emit(.plain, s[i..<(i + 1)]); i += 1; continue }
            if let marker = p.lineComments.first(where: { matches($0, at: i) }) {
                // "#" opens a comment in scripts but a color or id in CSS; "//" in a URL is not one.
                let isURLSlash = marker == "//" && i > 0 && s[i - 1] == ":"
                if !isURLSlash {
                    var j = i
                    while j < s.count, s[j] != "\n" { j += 1 }
                    emit(.comment, s[i..<j]); i = j; continue
                }
            }
            if let block = p.blockComment, matches(block.0, at: i) {
                var j = i + block.0.unicodeScalars.count
                while j < s.count, !matches(block.1, at: j) { j += 1 }
                j = min(j + block.1.unicodeScalars.count, s.count)
                emit(.comment, s[i..<j]); i = j; continue
            }
            if c.value < 128, p.quotes.contains(Character(c)) {
                var j = i + 1
                let multiline = c == "`"
                while j < s.count, s[j] != c {
                    if s[j] == "\\", j + 1 < s.count { j += 1 }
                    if s[j] == "\n", !multiline { break }
                    j += 1
                }
                if j < s.count, s[j] == c { j += 1 }
                // A JSON key (a string followed by a colon) reads as an attribute, not a value.
                let isKey = p.keywords.contains("null") && p.blockComment == nil && nextNonSpace(j) == ":"
                emit(isKey ? .attribute : .string, s[i..<j]); i = j; continue
            }
            if CharacterSet.decimalDigits.contains(c) {
                var j = i + 1
                while j < s.count, CharacterSet.alphanumerics.contains(s[j]) || s[j] == "." || s[j] == "_" { j += 1 }
                emit(.number, s[i..<j]); i = j; continue
            }
            if isIdentStart(c) || (p.css && (c == "." || c == "-")) {
                var j = i + 1
                while j < s.count, isIdent(s[j]) || (p.css && s[j] == "-") { j += 1 }
                let word = String(String.UnicodeScalarView(s[i..<j]))
                let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "@#$.-"))
                var kind = Kind.plain
                if p.css {
                    if nextNonSpace(j) == ":" { kind = .attribute }
                    else if word.hasPrefix(".") || word.hasPrefix("#") { kind = .type }
                    else if p.keywords.contains(word) { kind = .keyword }
                } else if word.hasPrefix("@") || (word.hasPrefix("#") && word.count > 1 && word.dropFirst().allSatisfy(\.isLetter)) {
                    kind = .attribute
                } else if p.keywords.contains(bare) {
                    kind = .keyword
                } else if word.hasPrefix("$") {
                    kind = .attribute
                } else if let first = word.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first), word.count > 1 {
                    kind = .type
                } else if nextNonSpace(j) == "(" {
                    kind = .call
                }
                emit(kind, s[i..<j]); i = j; continue
            }
            emit(.plain, s[i..<(i + 1)]); i += 1
        }
        if !current.isEmpty { runs.append((currentKind, current)) }

        var result = AttributedString()
        for (kind, scalars) in runs {
            var piece = AttributedString(String(scalars))
            if let color = color(kind) { piece.foregroundColor = color }
            result.append(piece)
        }
        return result
    }
}
