import AppKit
import FluenceFiles
import SwiftUI

/// One watched folder: how it is watched, and its ordered rules.
struct FRFolderPage: View {
    let store: FRStore
    let folderID: UUID
    let onRemoved: () -> Void
    @State private var editing: FRRule?
    @State private var ignoredText = ""

    private var folder: FRFolder? { store.folder(folderID) }

    var body: some View {
        if let editingRule = editing, let folder {
            FRRuleEditor(store: store, folder: folder, rule: editingRule, isNew: !folder.rules.contains { $0.id == editingRule.id }) { editing = nil }
        } else if let folder {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(folder)
                    if folder.mode == .preview, folder.approvedInPreview >= 20 { automaticOffer(folder) }
                    if !store.loops.isEmpty { loopWarning }
                    settings(folder)
                    rules(folder)
                    FRDescribeRuleCard(folder: folder) { editing = $0 }
                    existing(folder)
                    FRFinderCard(store: store, folder: folder)
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.automatic)
            // Files dropped on a folder's page go through its rules (and wait in Review).
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty, !folder.rules.isEmpty else { return false }
                FRSendToRules.send(files, to: folder)
                return true
            }
            .onAppear { ignoredText = folder.ignoredSubfolders.joined(separator: ", ") }
            .onChange(of: folderID) { ignoredText = store.folder(folderID)?.ignoredSubfolders.joined(separator: ", ") ?? "" }
        }
    }

    private func change(_ edit: (inout FRFolder) -> Void) {
        guard var f = folder else { return }
        edit(&f)
        store.update(f)
    }

    private func header(_ folder: FRFolder) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).font(.title3.weight(.semibold))
                Text(FRPlan.shortFolder(folder.path)).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).truncationMode(.middle)
                    .help(folder.path)
            }
            Spacer()
            Toggle("Watch", isOn: Binding(get: { folder.enabled }, set: { v in change { $0.enabled = v } }))
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier("fr-folder-enabled")
            WDIconButton(symbol: "magnifyingglass", label: "Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder.path)) }
            Menu {
                Button("Stop Watching This Folder", role: .destructive) {
                    let alert = NSAlert()
                    alert.messageText = "Stop watching “\(folder.name)”?"
                    alert.informativeText = "Its rules are removed from Folder Rules. No files are touched, and history stays."
                    alert.addButton(withTitle: "Stop Watching")
                    alert.addButton(withTitle: "Cancel")
                    if alert.runModal() == .alertFirstButtonReturn { store.removeFolder(folder.id); onRemoved() }
                }
            } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26) }
                .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("fr-folder-more")
        }
    }

    private func automaticOffer(_ folder: FRFolder) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(WDStyle.accent)
            Text("You've approved \(folder.approvedInPreview) changes here. Switch to Automatic so new files are sorted as they arrive?")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            WDButton(title: "Switch to Automatic", prominent: true, id: "fr-go-automatic") { change { $0.mode = .automatic } }
        }
        .padding(10)
        .background(WDStyle.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var loopWarning: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(WDStyle.warn)
            VStack(alignment: .leading, spacing: 2) {
                Text("These rules send files in a circle").font(.system(size: 12.5, weight: .semibold))
                Text(store.loops.joined(separator: "\n") + "\nFiles stop after 3 moves in an hour, but it's better to change one rule so they don't.")
                    .font(.caption).foregroundStyle(WDStyle.secondary)
            }
        }
        .padding(10)
        .background(WDStyle.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func settings(_ folder: FRFolder) -> some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                row("Mode") {
                    WDSegmented(options: FRMode.allCases.map { ($0, $0.title) }, selection: Binding(get: { folder.mode }, set: { v in change { $0.mode = v } }),
                                identifier: "fr-mode")
                    Text(folder.mode == .preview ? "Shows what would happen; nothing changes until you approve." : "Acts on new files as they arrive.")
                        .font(.caption).foregroundStyle(WDStyle.secondary)
                }
                row("Look in") {
                    Picker("", selection: Binding(get: { depthChoice(folder.depth) }, set: { v in change { $0.depth = v == -1 ? .allSubfolders : (v == 0 ? .topLevel : .levels(v)) } })) {
                        Text("This folder only").tag(0)
                        Text("This folder and every subfolder").tag(-1)
                        ForEach(1...5, id: \.self) { n in Text(n == 1 ? "Up to 1 level down" : "Up to \(n) levels down").tag(n) }
                    }
                    .labelsHidden().fixedSize().accessibilityIdentifier("fr-depth")
                }
                row("AI") {
                    Picker("", selection: Binding(get: { folder.aiPolicy }, set: { v in change { $0.aiPolicy = v } })) {
                        ForEach(FRAIPolicy.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize().accessibilityIdentifier("fr-ai-policy")
                }
                if folder.isICloud {
                    row("Only in iCloud") {
                        Picker("", selection: Binding(get: { folder.cloudFiles }, set: { v in change { $0.cloudFiles = v } })) {
                            ForEach(FRCloudFiles.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize().accessibilityIdentifier("fr-icloud-files")
                    }
                    Text("An iCloud folder should be watched by one Mac only, so two Macs never sort the same file.")
                        .font(.caption).foregroundStyle(WDStyle.secondary).padding(.leading, 112)
                }
                row("Wait for files") {
                    Stepper("\(Int(folder.settleSeconds)) seconds without changes", value: Binding(get: { folder.settleSeconds }, set: { v in change { $0.settleSeconds = v } }), in: 2...120, step: 1)
                        .font(.system(size: 12.5)).fixedSize().accessibilityIdentifier("fr-settle")
                }
                if folder.depth != .topLevel {
                    row("Skip subfolders") {
                        TextField("Names, separated by commas", text: $ignoredText)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                            .onSubmit { change { $0.ignoredSubfolders = ignoredText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
                            .accessibilityIdentifier("fr-ignored")
                    }
                }
                row("") {
                    Toggle("Leave code projects alone (folders with .git, package.json and the like)",
                           isOn: Binding(get: { folder.skipCodeProjects }, set: { v in change { $0.skipCodeProjects = v } }))
                        .toggleStyle(.checkbox).font(.system(size: 12.5)).accessibilityIdentifier("fr-skip-code")
                }
            }
        }
    }

    private func depthChoice(_ d: FRDepth) -> Int {
        switch d {
        case .topLevel: 0
        case .allSubfolders: -1
        case .levels(let n): min(max(n, 1), 5)
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(WDStyle.secondary).frame(width: 100, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) { content() }
            Spacer(minLength: 0)
        }
    }

    private func rules(_ folder: FRFolder) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    WDLabel("Rules, top to bottom")
                    Text("Each new file runs down the list; the first rule that matches acts on it.").font(.caption).foregroundStyle(WDStyle.secondary)
                }
                Spacer()
                WDButton(title: "New Rule", symbol: "plus", prominent: true, id: "fr-new-rule") {
                    editing = FRRule(name: "New rule", match: FRConditionGroup(mode: .all, conditions: [.kind([.image])]), actions: [.rename("{ai.title}")])
                }
            }
            if folder.rules.isEmpty {
                Text("No rules yet. Add one, or start from a preset when adding a folder.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(.vertical, 8)
            }
            ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                HStack(spacing: 10) {
                    Text("\(index + 1)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(WDStyle.tertiary).frame(width: 16)
                    Toggle("", isOn: Binding(get: { rule.enabled }, set: { v in var r = rule; r.enabled = v; store.setRule(r, in: folder.id) }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden().accessibilityLabel("Turn on " + rule.name)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(rule.name).font(.system(size: 13, weight: .semibold))
                            if rule.usesAI { WDBadge(text: "AI", tint: WDStyle.accent) }
                            if rule.keepChecking { WDBadge(text: "keeps checking") }
                        }
                        Text(FRDescribe.rule(rule)).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(2)
                    }
                    .opacity(rule.enabled ? 1 : 0.5)
                    Spacer()
                    FRSmallIconButton(symbol: "arrow.up", label: "Move Up") { store.moveRule(in: folder.id, from: [index], to: max(0, index - 1)) }
                        .disabled(index == 0)
                    FRSmallIconButton(symbol: "arrow.down", label: "Move Down") { store.moveRule(in: folder.id, from: [index], to: min(folder.rules.count, index + 2)) }
                        .disabled(index == folder.rules.count - 1)
                    WDButton(title: "Edit", id: "fr-edit-rule-\(index + 1)") { editing = rule }
                }
                .padding(10)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            }
        }
    }

    private func existing(_ folder: FRFolder) -> some View {
        WDCard(padding: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Files already here").font(.system(size: 13, weight: .semibold))
                    Text(store.scanCounts[folder.id].map { "\(wdPlural($0, "file")) sent to Review. Approve what you want changed." } ??
                         "Rules act on files that arrive from now on (age rules also check older files, into Review). Run them on what's already here to see the result in Review first.")
                        .font(.caption).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                WDButton(title: "Run on What's Here", symbol: "play", id: "fr-run-existing") { store.runExisting(folder.id) }
                    .disabled(folder.rules.isEmpty)
            }
        }
    }
}

/// Rules and conditions in plain words, for lists.
enum FRDescribe {
    static func rule(_ rule: FRRule) -> String {
        let when = rule.match.conditions.map(condition).joined(separator: rule.match.mode == .any ? " or " : " and ")
        let prefix = rule.match.mode == .none ? "Unless " : "If "
        let then = rule.actions.map(action).joined(separator: ", ")
        return (when.isEmpty ? "Every file" : prefix + when) + (then.isEmpty ? ": nothing yet" : ": " + then)
    }

    static func condition(_ c: FRCondition) -> String {
        switch c {
        case .kind(let k): "kind is " + (k.isEmpty ? "anything" : k.map { $0.title.lowercased() }.joined(separator: " or "))
        case .name(let op, let t): "name \(op.title) “\(t)”"
        case .fileExtension(let e): "extension is " + e.joined(separator: ", ")
        case .size(let cmp, let b): "size is \(cmp.title) \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))"
        case .date(let f, let op, let d): "\(f.title.lowercased()) \(op.title) \(d) days ago"
        case .source(let s): "downloaded from “\(s)”"
        case .tag(let has, let t): t.isEmpty ? (has ? "has any tag" : "has no tags") : (has ? "tagged \(t)" : "not tagged \(t)")
        case .depth(let cmp, let n): "\(cmp.title) \(n) folders down"
        case .insideSubfolder(let s): "inside a “\(s)” folder"
        case .textContains(let t): "text contains “\(t)”"
        case .aiSays(let q): "AI says it \(q)"
        case .aiCategory(let list): "AI picks a category (\(list.joined(separator: ", ")))"
        case .duplicate: "it's a copy of another file"
        }
    }

    /// "{ai.title}, {ai.date}" → "AI name, date in the file".
    static func template(_ t: String) -> String {
        var out = t
        for (token, words) in [("{ai.title}", "AI name"), ("{ai.description}", "AI description"), ("{ai.date}", "date in the file"),
                               ("{ai.category}", "AI category"), ("{name}", "current name"), ("{date}", "date")] {
            out = out.replacingOccurrences(of: token, with: words)
        }
        return out
    }

    static func action(_ a: FRAction) -> String {
        switch a {
        case .rename(let t): "rename to “\(template(t))”"
        case .move(let f, let s, _): "move to \(FRPlan.shortFolder(f))" + (s.isEmpty ? "" : "/\(template(s))")
        case .copy(let f, let s): "copy to \(FRPlan.shortFolder(f))" + (s.isEmpty ? "" : "/\(template(s))")
        case .tag(let t): "tag " + t.map(template).joined(separator: ", ")
        case .comment: "add a Finder comment"
        case .notify: "notify"
        case .sort(let s):
            "sort by content into " + (s.choices.map(\.label) + (s.subfoldersOf.isEmpty ? [] : ["subfolders of \(FRPlan.shortFolder(s.subfoldersOf))"])).joined(separator: ", ")
        }
    }
}
