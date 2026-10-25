import SwiftUI

// MARK: - Generators

enum WDLorem {
    static let classic = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in reprehenderit voluptate velit esse cillum fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim id est laborum".split(separator: " ").map(String.init)
    static let outdoor = "tent campsite trail backpack summit sleeping bag lantern ridge canyon river stove compass fleece boots meadow granite sunrise campfire pine alpine map gear weatherproof lightweight durable zipper vestibule rainfly stakes cooler hammock kayak paddle switchback overlook wilderness creek jacket headlamp thermal insulated waterproof portable folding foldable expedition basecamp bivy tarp trekking poles utensils canteen filter".split(separator: " ").map(String.init)

    static func words(_ n: Int, vocabulary: [String], startClassic: Bool) -> [String] {
        var out: [String] = []
        if startClassic && vocabulary == classic { out = Array(classic.prefix(min(n, 5))) }
        while out.count < n { out.append(vocabulary.randomElement() ?? "lorem") }
        return out
    }

    static func sentence(_ vocabulary: [String], startClassic: Bool = false) -> String {
        let length = Int.random(in: 7...15)
        var w = words(length, vocabulary: vocabulary, startClassic: startClassic)
        if startClassic && vocabulary == classic { w = Array(classic.prefix(5)) + words(length - 5, vocabulary: vocabulary, startClassic: false) }
        var s = w.joined(separator: " ")
        if length > 9, let at = Optional(Int.random(in: (startClassic ? 5 : 3)..<(w.count - 2))) { var parts = w; parts[at] += ","; s = parts.joined(separator: " ") }
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }

    static func paragraph(_ vocabulary: [String], first: Bool) -> String {
        (0..<Int.random(in: 3...6)).map { i in sentence(vocabulary, startClassic: first && i == 0) }.joined(separator: " ")
    }
}

enum WDFake {
    static let first = ["Ada", "Grace", "Alan", "Linus", "Margaret", "Dennis", "Barbara", "Tim", "Hedy", "Katherine", "Guido", "Radia", "Ken", "Sophie", "Yukihiro", "Anita", "Brendan", "Evelyn", "Mitchell", "Lena", "Carlos", "Priya", "Mateo", "Aiko", "Noah", "Emma", "Liam", "Olivia", "Ethan", "Ava"]
    static let last = ["Lovelace", "Hopper", "Turing", "Torvalds", "Hamilton", "Ritchie", "Liskov", "Berners-Lee", "Lamarr", "Johnson", "van Rossum", "Perlman", "Thompson", "Wilson", "Matsumoto", "Borg", "Eich", "Boyd", "Baker", "Silva", "Mendez", "Patel", "Garcia", "Tanaka", "Anderson", "Nguyen", "Brown", "Miller", "Clark", "Lewis"]
    static let cities: [(String, String, String)] = [("Rexburg", "ID", "83440"), ("Idaho Falls", "ID", "83402"), ("Boise", "ID", "83702"), ("Salt Lake City", "UT", "84101"), ("Provo", "UT", "84601"), ("Denver", "CO", "80202"), ("Portland", "OR", "97201"), ("Seattle", "WA", "98101"), ("Bozeman", "MT", "59715"), ("Phoenix", "AZ", "85001")]
    static let streets = ["Main St", "Oak Ave", "Pine Rd", "Maple Dr", "Cedar Ln", "Lakeview Blvd", "Mountain Way", "River Rd", "Sunset Ave", "College Ave"]
    static let companies = ["Cedar Ridge Outfitters", "Summit Supply Co.", "Trailhead Gear", "Alpine Works", "Basecamp Labs", "Northfork Goods", "Pinecone Provisions"]
    static let jobs = ["Web Developer", "Designer", "Product Manager", "Data Analyst", "QA Engineer", "Support Lead", "Photographer"]
    static let products = ["Ridge 3-Person Tent", "Alpine Pack 65L", "Cold Weather Sleeping Bag", "Trail Stove", "Summit Headlamp", "Granite Water Filter", "Basecamp Lantern", "Switchback Boots", "Fleece Jacket", "Trekking Poles"]
    static let categories = ["tents", "backpacks", "sleeping-bags", "cooking", "lighting", "footwear", "clothing"]

    struct Field: Hashable { let id: String; let label: String }
    static let fields: [Field] = [
        Field(id: "id", label: "id"), Field(id: "uuid", label: "uuid"), Field(id: "firstName", label: "firstName"), Field(id: "lastName", label: "lastName"), Field(id: "fullName", label: "fullName"),
        Field(id: "email", label: "email"), Field(id: "phone", label: "phone"), Field(id: "street", label: "street"), Field(id: "city", label: "city"), Field(id: "state", label: "state"), Field(id: "zip", label: "zip"),
        Field(id: "company", label: "company"), Field(id: "jobTitle", label: "jobTitle"), Field(id: "avatar", label: "avatar"), Field(id: "product", label: "product"), Field(id: "category", label: "category"),
        Field(id: "price", label: "price"), Field(id: "rating", label: "rating"), Field(id: "inStock", label: "inStock"), Field(id: "date", label: "date"), Field(id: "bio", label: "bio"),
    ]

    static func record(_ index: Int, fields: [String]) -> [(String, Any)] {
        let f = first.randomElement()!, l = last.randomElement()!
        let city = cities.randomElement()!
        var out: [(String, Any)] = []
        for field in fields {
            switch field {
            case "id": out.append((field, index + 1))
            case "uuid": out.append((field, UUID().uuidString.lowercased()))
            case "firstName": out.append((field, f))
            case "lastName": out.append((field, l))
            case "fullName": out.append((field, "\(f) \(l)"))
            case "email": out.append((field, "\(f).\(l)".lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "") + "@example.com"))
            case "phone": out.append((field, "208-555-\(String(format: "%04d", Int.random(in: 0...9999)))"))
            case "street": out.append((field, "\(Int.random(in: 100...9999)) \(streets.randomElement()!)"))
            case "city": out.append((field, city.0))
            case "state": out.append((field, city.1))
            case "zip": out.append((field, city.2))
            case "company": out.append((field, companies.randomElement()!))
            case "jobTitle": out.append((field, jobs.randomElement()!))
            case "avatar": out.append((field, "https://i.pravatar.cc/150?img=\(Int.random(in: 1...70))"))
            case "product": out.append((field, products.randomElement()!))
            case "category": out.append((field, categories.randomElement()!))
            case "price": out.append((field, Double(Int.random(in: 999...39999)) / 100))
            case "rating": out.append((field, Double(Int.random(in: 20...50)) / 10))
            case "inStock": out.append((field, Bool.random()))
            case "date": out.append((field, ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(Int.random(in: 0...(86400 * 365)))))))
            case "bio": out.append((field, WDLorem.sentence(WDLorem.outdoor)))
            default: break
            }
        }
        return out
    }

    static func json(_ rows: [[(String, Any)]]) -> String {
        func val(_ v: Any) -> String {
            switch v {
            case let s as String: return WDJSON.escape(s)
            case let b as Bool: return b ? "true" : "false"
            case let d as Double: return String(d)
            default: return "\(v)"
            }
        }
        if rows.isEmpty { return "[]" }
        return "[\n" + rows.map { r in "  {" + r.map { "\"\($0.0)\": \(val($0.1))" }.joined(separator: ", ") + "}" }.joined(separator: ",\n") + "\n]"
    }

    static func csv(_ rows: [[(String, Any)]]) -> String {
        guard let head = rows.first else { return "" }
        func cell(_ v: Any) -> String {
            let s = "\(v)"
            return s.contains(",") || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        return head.map { $0.0 }.joined(separator: ",") + "\n" + rows.map { $0.map { cell($0.1) }.joined(separator: ",") }.joined(separator: "\n")
    }
}

enum WDMarkdown {
    static func escape(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }

    static func inline(_ raw: String) -> String {
        var s = escape(raw)
        var codes: [String] = []
        // Protect code spans first.
        if let re = try? NSRegularExpression(pattern: "`([^`]+)`") {
            let ns = s as NSString
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                codes.insert("<code>" + ns.substring(with: m.range(at: 1)) + "</code>", at: 0)
                s = (s as NSString).replacingCharacters(in: m.range, with: "\u{1}\(codes.count - 1)\u{1}")
            }
        }
        func sub(_ pattern: String, _ template: String) { if let re = try? NSRegularExpression(pattern: pattern) { s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template) } }
        sub(#"!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;([^&]*)&quot;)?\)"#, "<img src=\"$2\" alt=\"$1\" loading=\"lazy\">")
        sub(#"\[([^\]]+)\]\(([^)\s]+)\)"#, "<a href=\"$2\">$1</a>")
        sub(#"\*\*([^*]+)\*\*|__([^_]+)__"#, "<strong>$1$2</strong>")
        sub(#"(?<![*\w])\*([^*\n]+)\*(?!\*)|(?<![_\w])_([^_\n]+)_(?![_\w])"#, "<em>$1$2</em>")
        sub(#"~~([^~]+)~~"#, "<del>$1</del>")
        // Only safe link schemes survive.
        if let re = try? NSRegularExpression(pattern: #"(href|src)="\s*(javascript|data|vbscript):[^"]*""#, options: [.caseInsensitive]) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "$1=\"#\"")
        }
        for (i, c) in codes.enumerated() { s = s.replacingOccurrences(of: "\u{1}\(i)\u{1}", with: c) }
        return s
    }

    static func html(_ source: String) -> String {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        var paragraph: [String] = []
        func flush() { if !paragraph.isEmpty { out.append("<p>" + inline(paragraph.joined(separator: " ")) + "</p>"); paragraph = [] } }
        func listItem(_ line: String) -> (ordered: Bool, text: String, indent: Int)? {
            let indent = line.prefix { $0 == " " }.count
            let t = line.trimmingCharacters(in: .whitespaces)
            if let m = t.range(of: #"^[-*+]\s+"#, options: .regularExpression) { return (false, String(t[m.upperBound...]), indent) }
            if let m = t.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) { return (true, String(t[m.upperBound...]), indent) }
            return nil
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                flush()
                let lang = String(t.dropFirst(3)).wdTrimmed
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                out.append("<pre><code" + (lang.isEmpty ? "" : " class=\"language-\(escape(lang))\"") + ">" + escape(code.joined(separator: "\n")) + "</code></pre>")
                i += 1; continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if let m = t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = t[..<m.upperBound].filter { $0 == "#" }.count
                out.append("<h\(level)>" + inline(String(t[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "# "))) + "</h\(level)>")
                i += 1; continue
            }
            if t.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { flush(); out.append("<hr>"); i += 1; continue }
            if t.hasPrefix(">") {
                flush()
                var quote: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") { quote.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1 }
                out.append("<blockquote>\n" + html(quote.joined(separator: "\n")) + "\n</blockquote>")
                continue
            }
            if t.contains("|"), i + 1 < lines.count, lines[i + 1].range(of: #"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$"#, options: .regularExpression) != nil {
                flush()
                func cells(_ l: String) -> [String] { l.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|")).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
                let head = cells(lines[i])
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { rows.append(cells(lines[i])); i += 1 }
                out.append("<table>\n<thead><tr>" + head.map { "<th scope=\"col\">" + inline($0) + "</th>" }.joined() + "</tr></thead>\n<tbody>\n" + rows.map { "<tr>" + $0.map { "<td>" + inline($0) + "</td>" }.joined() + "</tr>" }.joined(separator: "\n") + "\n</tbody>\n</table>")
                continue
            }
            if let first = listItem(line) {
                flush()
                let tag = first.ordered ? "ol" : "ul"
                var items: [String] = []
                while i < lines.count, let item = listItem(lines[i]), item.indent == first.indent || item.indent < first.indent + 2 {
                    var text = item.text
                    if let m = text.range(of: #"^\[( |x|X)\]\s+"#, options: .regularExpression) {
                        let done = text[m].contains("x") || text[m].contains("X")
                        text = "<input type=\"checkbox\" disabled" + (done ? " checked" : "") + "> " + inline(String(text[m.upperBound...]))
                    } else { text = inline(text) }
                    items.append("<li>" + text + "</li>")
                    i += 1
                }
                out.append("<\(tag)>\n" + items.joined(separator: "\n") + "\n</\(tag)>")
                continue
            }
            paragraph.append(t)
            i += 1
        }
        flush()
        return out.joined(separator: "\n")
    }
}

// MARK: - Screen

enum WDTextTab: String { case lorem, image, data, markdown }

@MainActor
@Observable
final class WDTextModel {
    static let shared = WDTextModel()
    var loremKind = "paragraphs"
    var loremCount = 3
    var loremOutdoor = true
    var loremFormat = "html"
    var loremText = ""
    var imgWidth = 600
    var imgHeight = 400
    var imgBackground = Color(red: 0.39, green: 0.40, blue: 0.95)
    var imgForeground = Color.white
    var imgLabel = ""
    var dataFields: Set<String> = ["id", "fullName", "email", "city"]
    var dataCount = 5
    var dataFormat = "json"
    var dataText = ""
    var markdown = "# Camping checklist\n\nPack **light**, pack *smart*.\n\n- [x] Tent\n- [ ] Stove\n- [ ] Headlamp\n\n> Leave no trace.\n\n```js\nconsole.log(\"ready\");\n```\n\n| Item | Weight |\n| --- | --- |\n| Tent | 3 lb |\n| Stove | 1 lb |\n"

    func generateLorem() {
        let vocab = loremOutdoor ? WDLorem.outdoor : WDLorem.classic
        switch loremKind {
        case "words": loremText = WDLorem.words(loremCount, vocabulary: vocab, startClassic: !loremOutdoor).joined(separator: " ")
        case "sentences":
            let list = (0..<loremCount).map { WDLorem.sentence(vocab, startClassic: $0 == 0 && !loremOutdoor) }
            loremText = loremFormat == "html" ? "<p>" + list.joined(separator: " ") + "</p>" : list.joined(separator: " ")
        case "list":
            let list = (0..<loremCount).map { _ in WDLorem.sentence(vocab) }
            loremText = loremFormat == "html" ? "<ul>\n" + list.map { "  <li>\($0)</li>" }.joined(separator: "\n") + "\n</ul>" : list.map { "- " + $0 }.joined(separator: "\n")
        default:
            let list = (0..<loremCount).map { WDLorem.paragraph(vocab, first: $0 == 0 && !loremOutdoor) }
            loremText = loremFormat == "html" ? list.map { "<p>\($0)</p>" }.joined(separator: "\n") : list.joined(separator: "\n\n")
        }
    }

    func generateData() {
        let ordered = WDFake.fields.map(\.id).filter { dataFields.contains($0) }
        let rows = (0..<dataCount).map { WDFake.record($0, fields: ordered) }
        switch dataFormat {
        case "csv": dataText = WDFake.csv(rows)
        case "js": dataText = "const data = " + WDFake.json(rows) + ";"
        default: dataText = WDFake.json(rows)
        }
    }

    var placeholderSVG: String {
        func css(_ c: Color) -> String {
            let ns = NSColor(c).usingColorSpace(.sRGB) ?? .gray
            return String(format: "#%02x%02x%02x", Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
        }
        let w = max(8, min(imgWidth, 4000)), h = max(8, min(imgHeight, 4000))
        let label = (imgLabel.wdTrimmed.isEmpty ? "\(w) × \(h)" : imgLabel.wdTrimmed).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        let size = max(12, min(w, h) / 6)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(w)\" height=\"\(h)\" viewBox=\"0 0 \(w) \(h)\" role=\"img\" aria-label=\"\(label)\"><rect width=\"100%\" height=\"100%\" fill=\"\(css(imgBackground))\"/><text x=\"50%\" y=\"50%\" fill=\"\(css(imgForeground))\" font-family=\"system-ui,sans-serif\" font-size=\"\(size)\" text-anchor=\"middle\" dominant-baseline=\"central\">\(label)</text></svg>"
    }
}

struct WDTextScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDTextModel.shared
    @State private var tab: WDTextTab

    init(dismiss: @escaping () -> Void, initialTab: WDTextTab = .lorem) {
        self.dismiss = dismiss
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        WDPage(title: "Text & Data Helpers", subtitle: "Lorem ipsum, placeholder images, fake data and Markdown") {
            VStack(spacing: 8) {
                WDSegmented(options: [(WDTextTab.lorem, "Lorem ipsum"), (.image, "Placeholder image"), (.data, "Fake data"), (.markdown, "Markdown")], selection: $tab, identifier: "text-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    switch tab {
                    case .lorem: lorem
                    case .image: image
                    case .data: data
                    case .markdown: markdown
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    // MARK: Lorem

    private var lorem: some View {
        @Bindable var model = model
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDSegmented(options: [("paragraphs", "Paragraphs"), ("sentences", "Sentences"), ("words", "Words"), ("list", "List")], selection: $model.loremKind, identifier: "lorem-kind")
                Stepper(value: $model.loremCount, in: 1...200) { Text("\(model.loremCount)").font(.system(size: 12, design: .monospaced)).frame(width: 30) }.fixedSize().accessibilityIdentifier("lorem-count")
                Toggle("Camping words", isOn: $model.loremOutdoor).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize()
                WDSegmented(options: [("html", "HTML"), ("text", "Text")], selection: $model.loremFormat, identifier: "lorem-format")
                Spacer()
                WDButton(title: "Generate", symbol: "wand.and.stars", prominent: true, id: "lorem-generate") { model.generateLorem() }
            }
            if model.loremText.isEmpty { WDEmpty(symbol: "text.alignleft", title: "Placeholder text", message: "Pick a length and press Generate. Camping words make it feel like your SleepOutside pages.") }
            else { WDCodeBlock(text: model.loremText, language: model.loremFormat == "html" ? .html : .plain).accessibilityIdentifier("lorem-output") }
        }
        .onAppear { if model.loremText.isEmpty { model.generateLorem() } }
        .onChange(of: model.loremKind) { model.generateLorem() }
        .onChange(of: model.loremFormat) { model.generateLorem() }
        .onChange(of: model.loremOutdoor) { model.generateLorem() }
        .onChange(of: model.loremCount) { model.generateLorem() }
    }

    // MARK: Placeholder image

    private var image: some View {
        @Bindable var model = model
        let svg = model.placeholderSVG
        let uri = WDSVG.dataURI(svg)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    WDLabel("Size")
                    TextField("600", value: $model.imgWidth, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).padding(6).frame(width: 60).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).accessibilityIdentifier("img-w")
                    Text("×")
                    TextField("400", value: $model.imgHeight, format: .number.grouping(.never)).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).padding(6).frame(width: 60).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).accessibilityIdentifier("img-h")
                }
                HStack(spacing: 5) {
                    ForEach([("Thumb", 150, 150), ("Card", 400, 300), ("Hero", 1200, 500), ("Avatar", 64, 64)], id: \.0) { name, w, h in
                        Button(name) { model.imgWidth = w; model.imgHeight = h }.buttonStyle(WDChipStyle())
                    }
                }
                HStack(spacing: 8) {
                    ColorPicker("Background", selection: $model.imgBackground).font(.system(size: 11.5))
                    ColorPicker("Text", selection: $model.imgForeground).font(.system(size: 11.5))
                }
                WDField(prompt: "Label (default: size)", text: $model.imgLabel, identifier: "img-label")
                WDWebView(html: "<!doctype html><body style=\"margin:0;display:grid;place-items:center;height:100vh;background:#f4f4f5\"><img src=\"\(uri.replacingOccurrences(of: "'", with: "%27"))\" style=\"max-width:96%;max-height:96%\"></body>", allowScripts: false, identifier: "img-preview")
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            }
            .frame(width: 300)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    snippet("<img> tag", "<img src=\"\(uri)\" alt=\"Placeholder\" width=\"\(model.imgWidth)\" height=\"\(model.imgHeight)\">", .html)
                    snippet("CSS background", "background: url(\"\(uri)\") center / cover;", .css)
                    snippet("SVG file", svg, .html)
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func snippet(_ title: String, _ code: String, _ lang: WDLanguage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WDStyle.secondary)
            WDCodeBlock(text: code, language: lang, maxHeight: 110)
        }
    }

    // MARK: Fake data

    private var data: some View {
        @Bindable var model = model
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                WDLabel("Fields")
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(WDFake.fields, id: \.self) { f in
                            Button(f.label) { if model.dataFields.contains(f.id) { model.dataFields.remove(f.id) } else { model.dataFields.insert(f.id) } }
                                .buttonStyle(WDChipStyle(prominent: model.dataFields.contains(f.id)))
                                .accessibilityIdentifier("data-field-" + f.id)
                        }
                    }
                }
                .scrollIndicators(.never)
                HStack(spacing: 8) {
                    Stepper(value: $model.dataCount, in: 1...200) { Text("\(model.dataCount) rows").font(.system(size: 12)) }.fixedSize().accessibilityIdentifier("data-count")
                    WDSegmented(options: [("json", "JSON"), ("csv", "CSV"), ("js", "JS")], selection: $model.dataFormat, identifier: "data-format")
                }
                HStack(spacing: 6) {
                    WDButton(title: "Generate", symbol: "wand.and.stars", prominent: true, id: "data-generate") { model.generateData() }
                    WDButton(title: "Mock API collection", symbol: "server.rack", id: "data-to-mock") { sendToMock() }
                        .disabled(model.dataFormat != "json" || model.dataText.isEmpty)
                }
            }
            .frame(width: 300)
            Group {
                if model.dataText.isEmpty { WDEmpty(symbol: "person.text.rectangle", title: "Sample records", message: "Pick fields and press Generate. Names, places and products are made up.") }
                else { WDCodeBlock(text: model.dataText, language: model.dataFormat == "csv" ? .plain : model.dataFormat == "js" ? .js : .json).accessibilityIdentifier("data-output") }
            }
        }
        .onAppear { if model.dataText.isEmpty { model.generateData() } }
    }

    private func sendToMock() {
        let server = WDMockServer.shared
        var r = WDMockResource(name: "people", seed: model.dataText)
        if model.dataFields.contains("product") { r.name = "products" }
        if server.state.resources.contains(where: { $0.name == r.name }) { r.name += "2" }
        server.state.resources.append(r)
        server.selection = .resource(r.id)
        navigation.show("Added /api/\(r.name) to the Mock API.")
        navigation.path.append(.tool("wd-mock"))
    }

    // MARK: Markdown

    private var markdown: some View {
        @Bindable var model = model
        let html = WDMarkdown.html(model.markdown)
        let page = "<!doctype html><html><head><meta charset=utf-8><style>body{font:14px/1.55 system-ui,sans-serif;margin:14px;color:#1d1d1f}pre{background:#f4f4f5;padding:10px;border-radius:8px;overflow:auto}code{font-family:ui-monospace,monospace;font-size:12.5px}blockquote{margin:0;padding-left:12px;border-left:3px solid #ccc;color:#555}table{border-collapse:collapse}td,th{border:1px solid #ddd;padding:4px 8px}img{max-width:100%}</style></head><body>\(html)</body></html>"
        return HStack(alignment: .top, spacing: 8) {
            WDCodeEditor(text: $model.markdown, language: .plain, identifier: "md-input", fontSize: 12)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                .frame(maxWidth: .infinity)
            VStack(spacing: 6) {
                HStack {
                    WDLabel("Result")
                    Spacer()
                    WDButton(title: "Copy HTML", symbol: "doc.on.doc", id: "md-copy") { wdCopy(html, navigation, message: "HTML copied") }
                }
                WDWebView(html: page, allowScripts: false, identifier: "md-preview")
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            }
            .frame(maxWidth: .infinity)
        }
    }
}
