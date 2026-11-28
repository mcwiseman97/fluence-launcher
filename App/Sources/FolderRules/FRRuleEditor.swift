import AppKit
import FluenceFiles
import SwiftUI

/// Editing one rule: when it applies, what it does, and a test run on the folder's latest files.
struct FRRuleEditor: View {
    let store: FRStore
    let folder: FRFolder
    @State var rule: FRRule
    let isNew: Bool
    let done: () -> Void
    @State private var testing = false
    @State private var results: [FRTestResult]?

    init(store: FRStore, folder: FRFolder, rule: FRRule, isNew: Bool, done: @escaping () -> Void) {
        self.store = store; self.folder = folder; self._rule = State(initialValue: rule); self.isNew = isNew; self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WDInnerBackButton(action: done)
                TextField("Rule name", text: $rule.name)
                    .textFieldStyle(.plain).font(.title3.weight(.semibold))
                    .accessibilityIdentifier("fr-rule-name")
                Spacer()
                if !isNew {
                    WDButton(title: "Delete Rule", tint: WDStyle.danger, id: "fr-delete-rule") {
                        store.deleteRule(rule.id, in: folder.id); done()
                    }
                }
                WDButton(title: isNew ? "Add Rule" : "Save", symbol: "checkmark", prominent: true, id: "fr-save-rule") {
                    store.setRule(rule, in: folder.id); done()
                }
                .disabled(rule.name.trimmingCharacters(in: .whitespaces).isEmpty || rule.actions.isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    conditions
                    actions
                    options
                    test
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.automatic)
        }
    }

    // MARK: When

    private var conditions: some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("When").font(.system(size: 13, weight: .semibold))
                    Picker("", selection: $rule.match.mode) {
                        ForEach(FRMatchMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize().accessibilityIdentifier("fr-match-mode")
                    Spacer()
                    Menu {
                        ForEach(FRConditionKind.allCases) { kind in
                            Button { rule.match.conditions.append(kind.make()) } label: { Label(kind.title, systemImage: kind.symbol) }
                        }
                    } label: { Label("Add Condition", systemImage: "plus") }
                        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                        .accessibilityIdentifier("fr-add-condition")
                }
                if rule.match.conditions.isEmpty {
                    Text("No conditions: the rule applies to every file.").font(.caption).foregroundStyle(WDStyle.secondary)
                }
                if rule.isTimeBased {
                    Label("This rule depends on age, so it is also checked every hour and when the Mac wakes. Files that were here before you added the folder wait in Review.", systemImage: "clock")
                        .font(.caption).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(rule.match.conditions.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 8) {
                        FRConditionRow(condition: $rule.match.conditions[i])
                        Spacer(minLength: 0)
                        FRSmallIconButton(symbol: "minus", label: "Remove Condition") { rule.match.conditions.remove(at: i) }
                    }
                    .padding(.vertical, 2)
                    if i < rule.match.conditions.count - 1 { Divider().opacity(0.4) }
                }
            }
        }
    }

    // MARK: Do

    private var actions: some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Do this").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Menu {
                        ForEach(FRActionKind.allCases) { kind in
                            Button { rule.actions.append(kind.make(folder: folder.path)) } label: { Label(kind.title, systemImage: kind.symbol) }
                        }
                    } label: { Label("Add Action", systemImage: "plus") }
                        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                        .accessibilityIdentifier("fr-add-action")
                }
                ForEach(rule.actions.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 8) {
                        FRActionRow(action: $rule.actions[i], folder: folder)
                        Spacer(minLength: 0)
                        FRSmallIconButton(symbol: "minus", label: "Remove Action") { rule.actions.remove(at: i) }
                    }
                    .padding(.vertical, 2)
                    if i < rule.actions.count - 1 { Divider().opacity(0.4) }
                }
                Text("Folder Rules never removes or deletes files: there is no such action. Names keep their extension, and a taken name becomes “Name 2”.")
                    .font(.caption).foregroundStyle(WDStyle.secondary)
            }
        }
    }

    private var options: some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Keep checking the rules below after this one matches", isOn: $rule.keepChecking)
                    .toggleStyle(.checkbox).font(.system(size: 12.5)).accessibilityIdentifier("fr-keep-checking")
                if rule.usesAI {
                    HStack(spacing: 10) {
                        Text("Ask me when the AI is less than").font(.system(size: 12.5))
                        Slider(value: $rule.confidenceFloor, in: 0.3...0.95, step: 0.05).frame(width: 160).accessibilityIdentifier("fr-confidence")
                        Text("\(Int(rule.confidenceFloor * 100))% sure").font(.system(size: 12.5)).monospacedDigit()
                    }
                    Text("Less certain answers wait in Review with the AI's suggestion instead of being applied.").font(.caption).foregroundStyle(WDStyle.secondary)
                }
            }
        }
    }

    // MARK: Test

    private var test: some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Test this rule").font(.system(size: 13, weight: .semibold))
                        Text("Runs it on the 12 newest files in \(folder.name). Nothing is changed.").font(.caption).foregroundStyle(WDStyle.secondary)
                    }
                    Spacer()
                    if testing { ProgressView().controlSize(.small) }
                    WDButton(title: testing ? "Testing…" : "Test", symbol: "play", id: "fr-test-rule") { runTest() }.disabled(testing)
                }
                if let results {
                    if results.isEmpty { Text("No files to test in this folder.").font(.caption).foregroundStyle(WDStyle.secondary) }
                    ForEach(results) { r in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: r.matched ? "checkmark.circle.fill" : "circle").foregroundStyle(r.matched ? WDStyle.good : WDStyle.tertiary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                Text(r.summary).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(2)
                                if let note = r.note { Text(note).font(.caption).foregroundStyle(WDStyle.warn) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func runTest() {
        testing = true
        results = nil
        let r = rule, id = folder.id
        Task {
            results = await store.test(r, in: id)
            testing = false
        }
    }
}

// MARK: - Conditions

enum FRConditionKind: String, CaseIterable, Identifiable {
    case kind, name, ext, size, date, source, tag, depth, subfolder, text, aiSays, aiCategory, duplicate
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kind: "Kind"
        case .name: "Name"
        case .ext: "Extension"
        case .size: "Size"
        case .date: "Date"
        case .source: "Downloaded from"
        case .tag: "Tags"
        case .depth: "How deep it is"
        case .subfolder: "Inside a subfolder named"
        case .text: "Text inside the file"
        case .aiSays: "AI says it…"
        case .aiCategory: "AI picks a category"
        case .duplicate: "Is a duplicate"
        }
    }
    var symbol: String {
        switch self {
        case .kind: "square.grid.2x2"
        case .name: "textformat"
        case .ext: "doc"
        case .size: "scalemass"
        case .date: "calendar"
        case .source: "safari"
        case .tag: "tag"
        case .depth: "square.stack.3d.down.right"
        case .subfolder: "folder"
        case .text: "text.magnifyingglass"
        case .aiSays: "sparkles"
        case .aiCategory: "sparkles.rectangle.stack"
        case .duplicate: "doc.on.doc"
        }
    }
    func make() -> FRCondition {
        switch self {
        case .kind: .kind([.image])
        case .name: .name(.contains, "")
        case .ext: .fileExtension(["pdf"])
        case .size: .size(.atLeast, 50 * 1_048_576)
        case .date: .date(.added, .olderThan, 30)
        case .source: .source("")
        case .tag: .tag(has: true, "")
        case .depth: .depth(.atMost, 1)
        case .subfolder: .insideSubfolder("")
        case .text: .textContains("")
        case .aiSays: .aiSays("is a receipt or invoice")
        case .aiCategory: .aiCategory(["Receipts", "School", "Work", "Personal"])
        case .duplicate: .duplicate
        }
    }
    static func of(_ c: FRCondition) -> FRConditionKind {
        switch c {
        case .kind: .kind
        case .name: .name
        case .fileExtension: .ext
        case .size: .size
        case .date: .date
        case .source: .source
        case .tag: .tag
        case .depth: .depth
        case .insideSubfolder: .subfolder
        case .textContains: .text
        case .aiSays: .aiSays
        case .aiCategory: .aiCategory
        case .duplicate: .duplicate
        }
    }
}

struct FRConditionRow: View {
    @Binding var condition: FRCondition

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Picker("", selection: Binding(get: { FRConditionKind.of(condition) }, set: { condition = $0.make() })) {
                ForEach(FRConditionKind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 190)
            .accessibilityIdentifier("fr-condition-kind")
            editor
        }
        .font(.system(size: 12.5))
    }

    @ViewBuilder private var editor: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { conditionFields }
    }

    @ViewBuilder private var conditionFields: some View {
        switch condition {
        case .kind(let kinds):
            FlowChips(all: FRKind.allCases.filter { $0 != .other }, selected: Set(kinds)) { condition = .kind(FRKind.allCases.filter($0.contains)) }
        case .name(let op, let text):
            Picker("", selection: Binding(get: { op }, set: { condition = .name($0, text) })) { ForEach(FRTextOp.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            FRTextField(prompt: op == .matchesPattern ? "IMG_*.heic" : "text", text: Binding(get: { text }, set: { condition = .name(op, $0) }))
        case .fileExtension(let list):
            FRListField(prompt: "pdf, jpg, heic", list: Binding(get: { list }, set: { condition = .fileExtension($0) }))
        case .size(let cmp, let bytes):
            Picker("", selection: Binding(get: { cmp }, set: { condition = .size($0, bytes) })) { ForEach(FRCompare.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            TextField("", value: Binding(get: { Double(bytes) / 1_048_576 }, set: { condition = .size(cmp, Int64(max(0, $0) * 1_048_576)) }), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 70)
            Text("MB")
        case .date(let field, let op, let days):
            Picker("", selection: Binding(get: { field }, set: { condition = .date($0, op, days) })) { ForEach(FRDateField.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            Picker("", selection: Binding(get: { op }, set: { condition = .date(field, $0, days) })) { ForEach(FRDateOp.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            TextField("", value: Binding(get: { days }, set: { condition = .date(field, op, max(0, $0)) }), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 56)
            Text("days ago")
        case .source(let s):
            FRTextField(prompt: "canvas.instructure.com", text: Binding(get: { s }, set: { condition = .source($0) }))
        case .tag(let has, let name):
            Picker("", selection: Binding(get: { has }, set: { condition = .tag(has: $0, name) })) { Text("has").tag(true); Text("doesn't have").tag(false) }
                .labelsHidden().fixedSize()
            FRTextField(prompt: "tag name (blank: any tag)", text: Binding(get: { name }, set: { condition = .tag(has: has, $0) }))
        case .depth(let cmp, let n):
            Picker("", selection: Binding(get: { cmp }, set: { condition = .depth($0, n) })) { ForEach(FRCompare.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            TextField("", value: Binding(get: { n }, set: { condition = .depth(cmp, max(0, $0)) }), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 50)
            Text("folders down (0 = directly inside)")
        case .insideSubfolder(let s):
            FRTextField(prompt: "Photos", text: Binding(get: { s }, set: { condition = .insideSubfolder($0) }))
        case .textContains(let t):
            FRTextField(prompt: "Order #", text: Binding(get: { t }, set: { condition = .textContains($0) }))
        case .aiSays(let q):
            Text("it").foregroundStyle(WDStyle.secondary)
            FRTextField(prompt: "is a receipt or invoice", text: Binding(get: { q }, set: { condition = .aiSays($0) }))
        case .duplicate:
            Text("same contents as an older file in the same folder").foregroundStyle(WDStyle.secondary)
        case .aiCategory(let list):
            FRListField(prompt: "Receipts, School, Work", list: Binding(get: { list }, set: { condition = .aiCategory($0) }))
        }
    }
}

/// Toggle chips for picking kinds.
struct FlowChips: View {
    let all: [FRKind]
    let selected: Set<FRKind>
    let onChange: (Set<FRKind>) -> Void
    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 86), spacing: 4)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(all) { kind in
                let on = selected.contains(kind)
                Button {
                    var s = selected
                    if on { s.remove(kind) } else { s.insert(kind) }
                    onChange(s)
                } label: {
                    Text(kind.title).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3).frame(maxWidth: .infinity)
                        .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
                        .background(Capsule().fill(on ? WDStyle.accent : Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(maxWidth: 420)
    }
}

/// A text field that edits its value as typed.
struct FRTextField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.roundedBorder).frame(minWidth: 160, maxWidth: 320)
    }
}

/// A comma-separated list, kept as typed while editing.
struct FRListField: View {
    let prompt: String
    @Binding var list: [String]
    @State private var text = ""
    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.roundedBorder).frame(minWidth: 160, maxWidth: 320)
            .onAppear { text = list.joined(separator: ", ") }
            .onChange(of: text) { list = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }
}

// MARK: - Actions

enum FRActionKind: String, CaseIterable, Identifiable {
    case rename, sort, move, copy, tag, comment, notify
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rename: "Rename"
        case .move: "Move to folder"
        case .copy: "Copy to folder"
        case .tag: "Add tags"
        case .comment: "Set Finder comment"
        case .notify: "Notify me"
        case .sort: "Sort by content"
        }
    }
    var symbol: String {
        switch self {
        case .rename: "character.cursor.ibeam"
        case .move: "folder"
        case .copy: "doc.on.doc"
        case .tag: "tag"
        case .comment: "text.bubble"
        case .notify: "bell"
        case .sort: "sparkles.rectangle.stack"
        }
    }
    func make(folder: String) -> FRAction {
        switch self {
        case .rename: .rename("{ai.title}")
        case .move: .move(folder: folder, subfolder: "", nested: .keepInPlace)
        case .copy: .copy(folder: folder, subfolder: "")
        case .tag: .tag(["{ai.category}"])
        case .comment: .comment("{ai.description}")
        case .notify: .notify
        case .sort: .sort(FRSortSpec())
        }
    }
    static func of(_ a: FRAction) -> FRActionKind {
        switch a {
        case .rename: .rename
        case .move: .move
        case .copy: .copy
        case .tag: .tag
        case .comment: .comment
        case .notify: .notify
        case .sort: .sort
        }
    }
}

struct FRActionRow: View {
    @Binding var action: FRAction
    let folder: FRFolder

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Picker("", selection: Binding(get: { FRActionKind.of(action) }, set: { action = $0.make(folder: folder.path) })) {
                ForEach(FRActionKind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 190)
            .accessibilityIdentifier("fr-action-kind")
            VStack(alignment: .leading, spacing: 6) { editor }
        }
        .font(.system(size: 12.5))
    }

    @ViewBuilder private var editor: some View {
        switch action {
        case .rename(let t):
            HStack(spacing: 6) {
                FRTemplateField(prompt: "{ai.title}", text: Binding(get: { t }, set: { action = .rename($0) }))
            }
            Text("Plain words by default: {ai.title} gives names like “Golden retriever on the beach”. The extension is always kept.")
                .font(.caption).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
        case .move(let f, let s, let nested):
            folderPicker(f) { action = .move(folder: $0, subfolder: s, nested: nested) }
            HStack(spacing: 6) {
                Text("into subfolder").foregroundStyle(WDStyle.secondary)
                FRTemplateField(prompt: "optional, like {ai.category}", text: Binding(get: { s }, set: { action = .move(folder: f, subfolder: $0, nested: nested) }))
            }
            if folder.depth != .topLevel {
                Picker("Files in subfolders", selection: Binding(get: { nested }, set: { action = .move(folder: f, subfolder: s, nested: $0) })) {
                    ForEach(FRNestedMove.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
        case .copy(let f, let s):
            folderPicker(f) { action = .copy(folder: $0, subfolder: s) }
            HStack(spacing: 6) {
                Text("into subfolder").foregroundStyle(WDStyle.secondary)
                FRTemplateField(prompt: "optional", text: Binding(get: { s }, set: { action = .copy(folder: f, subfolder: $0) }))
            }
        case .tag(let tags):
            FRListField(prompt: "Receipts, {ai.category}", list: Binding(get: { tags }, set: { action = .tag($0) }))
        case .comment(let t):
            FRTemplateField(prompt: "{ai.description}", text: Binding(get: { t }, set: { action = .comment($0) }))
            Text("Spotlight and Fluence's file search find files by their comment.").font(.caption).foregroundStyle(WDStyle.secondary)
        case .sort(let spec):
            FRSortEditor(spec: Binding(get: { spec }, set: { action = .sort($0) }), folder: folder)
        case .notify:
            Text("Mentions the file in the notch even when summaries are off.").font(.caption).foregroundStyle(WDStyle.secondary)
        }
    }

    private func folderPicker(_ path: String, set: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").foregroundStyle(WDStyle.accent)
            Text(path.isEmpty ? "Choose a folder" : FRPlan.shortFolder(path)).lineLimit(1).truncationMode(.middle).help(path)
            WDButton(title: "Choose…", id: "fr-choose-folder") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                panel.prompt = "Use Folder"
                panel.directoryURL = URL(fileURLWithPath: path.isEmpty ? folder.path : path)
                guard panel.runModal() == .OK, let url = panel.url else { return }
                if let why = FRPaths.destinationBlockReason(url.path) {
                    let alert = NSAlert(); alert.messageText = "That folder can't be used"; alert.informativeText = why; alert.runModal(); return
                }
                set(url.path)
            }
        }
    }
}

/// A template field with a menu of tokens.
struct FRTemplateField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 4) {
            TextField(prompt, text: $text).textFieldStyle(.roundedBorder).frame(minWidth: 180, maxWidth: 300)
            Menu {
                ForEach(FRTemplate.tokens) { token in
                    Button { text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + token.insert } label: {
                        Text(token.title + "  " + token.insert)
                    }
                    .help(token.detail)
                }
            } label: { Image(systemName: "curlybraces") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize()
                .help("Insert a token")
        }
    }
}

/// A small round icon button for rows (remove, move up, move down), lighter than a full chip.
struct FRSmallIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .overlay(Circle().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                .contentShape(Circle())
                .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The places "Sort by content" may choose from.
struct FRSortEditor: View {
    @Binding var spec: FRSortSpec
    let folder: FRFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The AI reads each file and picks the place that fits. When none does, the file is left where it is.")
                .font(.caption).foregroundStyle(WDStyle.secondary)
            ForEach(spec.choices.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    TextField("What goes here", text: $spec.choices[i].label).textFieldStyle(.roundedBorder).frame(width: 190)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(WDStyle.tertiary)
                    Text(FRPlan.shortFolder(spec.choices[i].folder)).lineLimit(1).truncationMode(.middle).help(spec.choices[i].folder)
                    WDButton(title: "Change…", id: "fr-sort-change") { pick(spec.choices[i].folder) { spec.choices[i].folder = $0 } }
                    FRSmallIconButton(symbol: "minus", label: "Remove Place") { spec.choices.remove(at: i) }
                }
            }
            HStack(spacing: 6) {
                WDButton(title: "Add Folder…", symbol: "plus", id: "fr-sort-add") {
                    pick(folder.path) { path in spec.choices.append(FRChoice(label: (path as NSString).lastPathComponent, folder: path)) }
                }
                WDButton(title: "Add Canvas Courses…", symbol: "graduationcap", id: "fr-sort-canvas") { addCourses() }
            }
            HStack(spacing: 6) {
                Toggle("Also any existing subfolder of", isOn: Binding(get: { !spec.subfoldersOf.isEmpty }, set: { spec.subfoldersOf = $0 ? folder.path : "" }))
                    .toggleStyle(.checkbox).accessibilityIdentifier("fr-sort-subfolders")
                if !spec.subfoldersOf.isEmpty {
                    Text(FRPlan.shortFolder(spec.subfoldersOf)).lineLimit(1)
                    WDButton(title: "Change…", id: "fr-sort-parent") { pick(spec.subfoldersOf) { spec.subfoldersOf = $0 } }
                }
            }
            if folder.depth != .topLevel {
                Picker("Files in subfolders", selection: $spec.nested) {
                    ForEach(FRNestedMove.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
        }
    }

    private func pick(_ start: String, _ use: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = URL(fileURLWithPath: start)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let why = FRPaths.destinationBlockReason(url.path) {
            let alert = NSAlert(); alert.messageText = "That folder can't be used"; alert.informativeText = why; alert.runModal(); return
        }
        use(url.path)
    }

    /// One place per current Canvas course, each a folder inside the one picked.
    private func addCourses() {
        CanvasStore.shared.loadIfNeeded()
        let hidden = CanvasStore.shared.hiddenCourseIDs
        let courses = CanvasStore.shared.courses.filter { !hidden.contains($0.id.value) }
        guard !courses.isEmpty else {
            let alert = NSAlert(); alert.messageText = "No Canvas courses yet"
            alert.informativeText = "Connect Canvas in Fluence and let it load your courses, then try again."; alert.runModal(); return
        }
        pick(folder.path) { parent in
            for course in courses {
                guard let name = FRNames.safeComponent(course.title) else { continue }
                let path = (parent as NSString).appendingPathComponent(name)
                if !spec.choices.contains(where: { $0.folder == path }) { spec.choices.append(FRChoice(label: course.title, folder: path)) }
            }
        }
    }
}
