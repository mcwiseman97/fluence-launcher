import SwiftUI

// MARK: - Stash, merge and conflict helpers for the Git panel

struct WDStash: Identifiable, Hashable {
    var ref: String        // stash@{0}
    var message: String
    var id: String { ref }
}

struct WDConflictHunk: Identifiable {
    var id: Int
    var ours: [String]
    var theirs: [String]
    var oursLabel: String
    var theirsLabel: String
}

enum WDConflictSegment {
    case text([String])
    case conflict(WDConflictHunk)
}

enum WDConflict {
    enum Choice { case ours, theirs, both }

    static func parse(_ text: String) -> [WDConflictSegment] {
        let lines = text.components(separatedBy: "\n")
        var out: [WDConflictSegment] = []
        var plain: [String] = []
        var i = 0
        var hunkID = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("<<<<<<< ") || line == "<<<<<<<" {
                var ours: [String] = [], theirs: [String] = []
                let oursLabel = String(line.dropFirst(8))
                var theirsLabel = ""
                var section = 0
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    if l.hasPrefix("|||||||") { section = 2 }
                    else if l == "=======" { section = 1 }
                    else if l.hasPrefix(">>>>>>> ") || l == ">>>>>>>" { theirsLabel = String(l.dropFirst(8)); break }
                    else if section == 0 { ours.append(l) } else if section == 1 { theirs.append(l) }
                    i += 1
                }
                if !plain.isEmpty { out.append(.text(plain)); plain = [] }
                out.append(.conflict(WDConflictHunk(id: hunkID, ours: ours, theirs: theirs, oursLabel: oursLabel, theirsLabel: theirsLabel)))
                hunkID += 1
                i += 1
                continue
            }
            plain.append(line)
            i += 1
        }
        if !plain.isEmpty { out.append(.text(plain)) }
        return out
    }

    static func resolve(_ text: String, hunk: Int, choice: Choice) -> String {
        var lines: [String] = []
        for seg in parse(text) {
            switch seg {
            case .text(let t): lines += t
            case .conflict(let h):
                if h.id == hunk {
                    switch choice {
                    case .ours: lines += h.ours
                    case .theirs: lines += h.theirs
                    case .both: lines += h.ours + h.theirs
                    }
                } else {
                    lines += ["<<<<<<< " + h.oursLabel] + h.ours + ["======="] + h.theirs + [">>>>>>> " + h.theirsLabel]
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension WDGitModel {
    // MARK: Stash

    func loadStashes() async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["stash", "list", "--format=%gd%x1f%s"], in: repo.url)
        stashes = r.out.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return p.count == 2 ? WDStash(ref: p[0], message: p[1]) : nil
        }
        if selectedStash == nil || !stashes.contains(where: { $0.ref == selectedStash }) { selectedStash = stashes.first?.ref }
        await loadStashDiff()
    }

    func loadStashDiff() async {
        guard let repo = selected, let ref = selectedStash else { stashDiff = []; return }
        let r = await WDGit.run(["stash", "show", "-p", "--include-untracked", ref], in: repo.url)
        let text = r.ok ? r.out : (await WDGit.run(["stash", "show", "-p", ref], in: repo.url)).out
        stashDiff = WDGit.parseDiff(text).lines
    }

    func stashChanges(message: String) async {
        guard let repo = selected, snapshot?.dirty == true else { banner = ("Nothing to stash.", true); return }
        busy = "Stashing…"
        defer { busy = nil }
        var args = ["stash", "push", "--include-untracked"]
        if !message.wdTrimmed.isEmpty { args += ["-m", message.wdTrimmed] }
        let r = await WDGit.run(args, in: repo.url)
        banner = r.ok ? ("Changes stashed. Your working tree is clean.", false) : (r.combined.wdTrimmed, true)
        await refreshSelected()
        await loadStashes()
    }

    func stashApply(_ ref: String, drop: Bool) async {
        guard let repo = selected else { return }
        busy = drop ? "Popping…" : "Applying…"
        defer { busy = nil }
        let r = await WDGit.run(["stash", drop ? "pop" : "apply", ref], in: repo.url)
        if !r.ok && r.combined.contains("CONFLICT") { banner = ("The stash conflicts with your changes. Resolve the files in the Merge tab.", true) }
        else { banner = r.ok ? (drop ? "Stash applied and removed." : "Stash applied.", false) : (friendlyGitError(r.combined), true) }
        await refreshSelected()
        await loadStashes()
    }

    func stashDrop(_ ref: String) async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["stash", "drop", ref], in: repo.url)
        banner = r.ok ? ("Stash deleted.", false) : (r.combined.wdTrimmed, true)
        await loadStashes()
    }

    // MARK: Merge and conflicts

    func loadMergeState() async {
        guard let repo = selected else { return }
        let head = await WDGit.run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: repo.url)
        mergeInProgress = head.ok
        if head.ok { mergingBranch = (await WDGit.run(["name-rev", "--name-only", "MERGE_HEAD"], in: repo.url)).out.wdTrimmed }
        let files = (snapshot?.changes ?? []).filter(\.conflicted).map(\.path)
        conflictFiles = files
        if selectedConflict == nil || !files.contains(selectedConflict!) { selectedConflict = files.first }
        await loadConflictText()
    }

    func loadConflictText() async {
        guard let repo = selected, let file = selectedConflict else { conflictSegments = []; return }
        let url = repo.url.appending(path: file)
        guard url.standardizedFileURL.path.hasPrefix(repo.url.standardizedFileURL.path),
              let text = try? String(contentsOf: url, encoding: .utf8) else { conflictSegments = []; return }
        conflictSegments = WDConflict.parse(text)
    }

    func resolveHunk(_ hunk: Int, _ choice: WDConflict.Choice) async {
        guard let repo = selected, let file = selectedConflict else { return }
        let url = repo.url.appending(path: file)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? WDConflict.resolve(text, hunk: hunk, choice: choice).write(to: url, atomically: true, encoding: .utf8)
        await loadConflictText()
    }

    var selectedConflictHasMarkers: Bool { conflictSegments.contains { if case .conflict = $0 { return true } else { return false } } }

    func markResolved() async {
        guard let repo = selected, let file = selectedConflict, !selectedConflictHasMarkers else { return }
        let r = await WDGit.run(["add", "--", file], in: repo.url)
        banner = r.ok ? ("\(file) marked as resolved.", false) : (r.combined.wdTrimmed, true)
        await refreshSelected()
        await loadMergeState()
    }

    func merge(_ branch: String) async {
        guard let repo = selected, snapshot?.dirty != true else { banner = ("Commit or stash your changes first, then merge.", true); return }
        busy = "Merging…"
        defer { busy = nil }
        let r = await WDGit.run(["merge", "--no-edit", branch], in: repo.url, timeout: 60)
        if r.ok { banner = (r.out.contains("Already up to date") ? "Already up to date." : "Merged \(branch).", false) }
        else if r.combined.contains("CONFLICT") { banner = ("Merge conflicts in some files. Resolve each one below.", true) }
        else { banner = (friendlyGitError(r.combined), true) }
        await refreshSelected()
        await loadMergeState()
    }

    func pullMerge() async {
        guard let repo = selected else { return }
        busy = "Merging remote changes…"
        defer { busy = nil }
        let r = await WDGit.run(["pull", "--no-rebase", "--no-edit"], in: repo.url, timeout: 90)
        if r.ok { banner = ("Pulled and merged the remote changes.", false) }
        else if r.combined.contains("CONFLICT") { banner = ("Merge conflicts in some files. Resolve each one below.", true) }
        else { banner = (friendlyGitError(r.combined), true) }
        await refreshSelected()
        await loadMergeState()
    }

    func abortMerge() async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["merge", "--abort"], in: repo.url)
        banner = r.ok ? ("Merge cancelled. Everything is back as it was.", false) : (r.combined.wdTrimmed, true)
        await refreshSelected()
        await loadMergeState()
    }

    func finishMerge() async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["commit", "--no-edit"], in: repo.url)
        banner = r.ok ? ("Merge committed.", false) : (r.combined.wdTrimmed, true)
        await refreshSelected()
        await loadMergeState()
    }

    // MARK: .gitignore

    func ignore(_ path: String) async {
        guard let repo = selected else { return }
        let file = repo.url.appending(path: ".gitignore")
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let entry = path.hasPrefix("/") ? path : path
        if text.components(separatedBy: "\n").contains(entry) { banner = ("\(path) is already in .gitignore.", false); return }
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += entry + "\n"
        do { try text.write(to: file, atomically: true, encoding: .utf8); banner = ("Added \(path) to .gitignore.", false) } catch { banner = ("Couldn't write .gitignore.", true) }
        // A file already tracked stays tracked; say so.
        if (await WDGit.run(["ls-files", "--error-unmatch", "--", path], in: repo.url)).ok {
            banner = ("Added to .gitignore, but \(path) is already tracked. Run: git rm --cached \(path)", true)
        }
        await refreshSelected()
    }

    // MARK: Commit message ideas

    func messageSuggestions() -> [String] {
        guard let snap = snapshot else { return [] }
        let chosen = snap.stagedCount > 0 ? snap.changes.filter(\.staged) : snap.changes
        guard !chosen.isEmpty else { return [] }
        let paths = chosen.map(\.path)
        let names = paths.map { ($0 as NSString).lastPathComponent }
        let exts = Set(paths.map { ($0 as NSString).pathExtension.lowercased() })
        let allNew = chosen.allSatisfy { $0.untracked || $0.index == "A" }
        let allDeleted = chosen.allSatisfy { $0.index == "D" || $0.work == "D" }
        var type = allNew ? "feat" : "fix"
        if exts.isSubset(of: ["md", "txt"]) { type = "docs" }
        else if exts.isSubset(of: ["css", "scss", "sass", "less"]) { type = "style" }
        else if paths.allSatisfy({ $0.lowercased().contains("test") || $0.lowercased().contains("spec") }) { type = "test" }
        else if paths.allSatisfy({ ["package.json", "package-lock.json", "vite.config.js", ".gitignore", ".env.example"].contains(($0 as NSString).lastPathComponent) }) { type = "chore" }
        else if allDeleted { type = "chore" }
        let scope = commonScope(paths)
        let verb = allNew ? "Add" : allDeleted ? "Remove" : "Update"
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        var list = ["\(verb) \(shown)"]
        list.append("\(type)\(scope.map { "(\($0))" } ?? ""): \(verb.lowercased()) \(shown)")
        if let scope { list.append("\(verb) \(scope): \(shown)") }
        return Array(NSOrderedSet(array: list)) as? [String] ?? list
    }

    private func commonScope(_ paths: [String]) -> String? {
        let tops = Set(paths.map { $0.split(separator: "/").first.map(String.init) ?? "" })
        guard tops.count == 1, let t = tops.first, paths.allSatisfy({ $0.contains("/") }), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Views

struct WDStashView: View {
    @Bindable var model: WDGitModel
    @State private var message = ""
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                WDField(prompt: "Stash message (optional)", text: $message, identifier: "stash-message")
                WDButton(title: "Stash changes", symbol: "tray.and.arrow.down", prominent: true, id: "stash-save") {
                    let m = message; message = ""; Task { await model.stashChanges(message: m) }
                }
                .disabled(model.snapshot?.dirty != true)
            }
            if model.stashes.isEmpty {
                WDEmpty(symbol: "tray", title: "No stashes", message: "A stash puts your uncommitted work aside so you can switch branches or pull, then bring it back.")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.stashes) { s in
                                Button { model.selectedStash = s.ref } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(s.message).font(.system(size: 12, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(s.ref).font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.selectedStash == s.ref ? WDStyle.accent.opacity(0.2) : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("stash-item-" + s.ref)
                            }
                        }
                    }
                    .scrollIndicators(.never).frame(width: 190)
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            if let ref = model.selectedStash {
                                WDButton(title: "Apply", symbol: "arrow.uturn.forward", id: "stash-apply") { Task { await model.stashApply(ref, drop: false) } }
                                WDButton(title: "Pop", symbol: "arrow.uturn.forward.circle", id: "stash-pop") { Task { await model.stashApply(ref, drop: true) } }
                                WDButton(title: "Delete", symbol: "trash", tint: WDStyle.danger, id: "stash-drop") {
                                    wdConfirm(navigation, windowed: windowed, title: "Delete this stash?", message: "The stashed changes are gone for good.", confirmTitle: "Delete") { Task { await model.stashDrop(ref) } }
                                }
                            }
                            Spacer()
                        }
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(model.stashDiff) { line in
                                    Text(line.text.isEmpty ? " " : line.text).font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(line.kind == .add ? WDStyle.good : line.kind == .remove ? WDStyle.danger : line.kind == .hunk ? WDStyle.accent : line.kind == .meta ? WDStyle.secondary : Color.primary)
                                        .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .task { await model.loadStashes() }
        .onChange(of: model.selectedStash) { Task { await model.loadStashDiff() } }
    }
}

struct WDMergeView: View {
    @Bindable var model: WDGitModel
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        VStack(spacing: 8) {
            if model.mergeInProgress || !model.conflictFiles.isEmpty { inProgress } else { start }
        }
        .task { await model.loadMergeState() }
        .onChange(of: model.selectedConflict) { Task { await model.loadConflictText() } }
    }

    private var start: some View {
        VStack(spacing: 10) {
            WDEmpty(symbol: "arrow.triangle.merge", title: "No merge in progress", message: "Merge another branch into \(model.snapshot?.branch ?? "this branch"), or bring in what teammates pushed. Conflicts are resolved here, hunk by hunk.")
            HStack(spacing: 8) {
                Menu {
                    ForEach(model.branches.filter { $0 != model.snapshot?.branch }, id: \.self) { b in Button(b) { Task { await model.merge(b) } } }
                } label: { Label("Merge a branch into \(model.snapshot?.branch ?? "this one")…", systemImage: "arrow.triangle.merge") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("merge-branch")
                if model.snapshot?.upstream != nil {
                    WDButton(title: "Pull and merge", symbol: "arrow.down.circle", id: "merge-pull") { Task { await model.pullMerge() } }
                }
            }
            .padding(.bottom, 20)
        }
    }

    private var inProgress: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                WDBadge(text: "Merging" + (model.mergingBranch.isEmpty ? "" : " \(model.mergingBranch)"), tint: WDStyle.warn)
                Text(model.conflictFiles.isEmpty ? "All conflicts resolved." : "\(wdPlural(model.conflictFiles.count, "file")) still conflicted").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                Spacer()
                WDButton(title: "Abort merge", symbol: "xmark.circle", tint: WDStyle.danger, id: "merge-abort") {
                    wdConfirm(navigation, windowed: windowed, title: "Abort the merge?", message: "Your branch goes back to how it was before the merge. Resolved conflicts are discarded.", confirmTitle: "Abort Merge") { Task { await model.abortMerge() } }
                }
                WDButton(title: "Finish merge", symbol: "checkmark.circle", prominent: true, id: "merge-finish") { Task { await model.finishMerge() } }
                    .disabled(!model.conflictFiles.isEmpty)
            }
            if !model.conflictFiles.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.conflictFiles, id: \.self) { f in
                                Button { model.selectedConflict = f } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WDStyle.danger).font(.system(size: 10))
                                        Text(f).font(.system(size: 11.5)).lineLimit(1).truncationMode(.head)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.selectedConflict == f ? WDStyle.accent.opacity(0.2) : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("conflict-file-" + f)
                            }
                        }
                    }
                    .scrollIndicators(.never).frame(width: 170)
                    conflictEditor.frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            } else { Spacer() }
        }
    }

    private var conflictEditor: some View {
        VStack(spacing: 6) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(model.conflictSegments.enumerated()), id: \.offset) { _, seg in
                        switch seg {
                        case .text(let lines):
                            let shown = lines.count > 6 ? Array(lines.prefix(2)) + ["⋯ \(lines.count - 4) unchanged lines ⋯"] + Array(lines.suffix(2)) : lines
                            Text(shown.joined(separator: "\n")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                        case .conflict(let h):
                            VStack(alignment: .leading, spacing: 4) {
                                side("Yours (\(h.oursLabel))", h.ours, WDStyle.accent)
                                side("Theirs (\(h.theirsLabel))", h.theirs, WDStyle.warn)
                                HStack(spacing: 5) {
                                    WDButton(title: "Keep yours", id: "conflict-ours") { Task { await model.resolveHunk(h.id, .ours) } }
                                    WDButton(title: "Keep theirs", id: "conflict-theirs") { Task { await model.resolveHunk(h.id, .theirs) } }
                                    WDButton(title: "Keep both", id: "conflict-both") { Task { await model.resolveHunk(h.id, .both) } }
                                }
                            }
                            .padding(7).background(WDStyle.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            if !model.selectedConflictHasMarkers && model.selectedConflict != nil {
                WDButton(title: "Mark \(model.selectedConflict ?? "file") as resolved", symbol: "checkmark", prominent: true, id: "conflict-resolved") { Task { await model.markResolved() } }
            }
        }
    }

    private func side(_ title: String, _ lines: [String], _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
            Text(lines.isEmpty ? "(nothing)" : lines.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).padding(5)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
