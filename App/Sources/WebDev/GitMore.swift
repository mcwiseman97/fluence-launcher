import AppKit
import SwiftUI

// MARK: - Data

struct WDRepoSummary: Sendable {
    var stashes = 0
    var branches = 0
    var lastHash = ""
    var lastSubject = ""
    var lastAuthor = ""
    var lastDate: Date?
}

struct WDCommitFile: Identifiable, Hashable, Sendable {
    var path: String
    var added: Int?
    var removed: Int?
    var id: String { path }
}

struct WDBranchInfo: Identifiable, Hashable, Sendable {
    var full: String          // refs/heads/x or refs/remotes/origin/x
    var name: String          // x or origin/x
    var isRemote: Bool
    var isCurrent: Bool
    var upstream: String?
    var ahead = 0
    var behind = 0
    var gone = false
    var date: Date
    var subject: String
    var merged = false
    var id: String { full }
    /// The name without its remote, for matching a remote branch to a local one.
    var shortName: String { isRemote ? String(name.drop(while: { $0 != "/" }).dropFirst()) : name }
}

enum WDGitParse {
    /// `ahead 2, behind 1` / `gone` as printed by `%(upstream:track,nobracket)`.
    static func track(_ text: String) -> (ahead: Int, behind: Int, gone: Bool) {
        var ahead = 0, behind = 0, gone = false
        for part in text.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("ahead ") { ahead = Int(p.dropFirst(6)) ?? 0 }
            else if p.hasPrefix("behind ") { behind = Int(p.dropFirst(7)) ?? 0 }
            else if p == "gone" { gone = true }
        }
        return (ahead, behind, gone)
    }

    static let branchFormat = "%(refname)%1f%(refname:short)%1f%(HEAD)%1f%(upstream:short)%1f%(upstream:track,nobracket)%1f%(committerdate:unix)%1f%(subject)"

    static func branches(_ text: String, merged: Set<String>) -> [WDBranchInfo] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 7 else { return nil }
            let remote = p[0].hasPrefix("refs/remotes/")
            if remote && (p[1].hasSuffix("/HEAD") || !p[1].contains("/")) { return nil }
            let t = track(p[4])
            return WDBranchInfo(full: p[0], name: p[1], isRemote: remote, isCurrent: p[2] == "*", upstream: p[3].isEmpty ? nil : p[3],
                                ahead: t.ahead, behind: t.behind, gone: t.gone,
                                date: Date(timeIntervalSince1970: TimeInterval(p[5]) ?? 0), subject: p[6], merged: merged.contains(p[0]))
        }
    }

    /// `numstat` lines; a binary file prints `-` for both counts.
    static func numstat(_ text: String) -> [WDCommitFile] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 3 else { return nil }
            return WDCommitFile(path: p[2], added: Int(p[0]), removed: Int(p[1]))
        }
    }

    static func validBranchName(_ name: String) -> Bool {
        let n = name.wdTrimmed
        return !n.isEmpty && !n.hasPrefix("-") && !n.contains(" ") && n.count < 200
    }
}

// MARK: - Model

extension WDGitModel {
    func loadSummaries() async {
        let list = repos
        await withTaskGroup(of: (String, WDRepoSummary).self) { group in
            for repo in list {
                group.addTask {
                    var summary = WDRepoSummary()
                    let stash = await WDGit.run(["stash", "list"], in: repo.url)
                    summary.stashes = stash.out.split(whereSeparator: \.isNewline).count
                    let heads = await WDGit.run(["for-each-ref", "--format=x", "refs/heads"], in: repo.url)
                    summary.branches = heads.out.split(whereSeparator: \.isNewline).count
                    let last = await WDGit.run(["log", "-1", "--format=%h%x1f%at%x1f%an%x1f%s"], in: repo.url)
                    let p = last.out.wdTrimmed.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                    if last.ok, p.count == 4 {
                        summary.lastHash = p[0]
                        summary.lastDate = TimeInterval(p[1]).map { Date(timeIntervalSince1970: $0) }
                        summary.lastAuthor = p[2]
                        summary.lastSubject = p[3]
                    }
                    return (repo.id, summary)
                }
            }
            for await (id, summary) in group { summaries[id] = summary }
        }
    }

    /// Fetches every repo that has a remote (read-only: it never changes a working tree).
    func fetchAll() async {
        fetchingAll = true
        defer { fetchingAll = false }
        let targets = repos.filter { snapshots[$0.id]?.remoteURL != nil }
        let failures = await withTaskGroup(of: Bool.self) { group -> Int in
            for repo in targets { group.addTask { await WDGit.run(["fetch", "--prune"], in: repo.url, timeout: 90).ok } }
            var failed = 0
            for await ok in group where !ok { failed += 1 }
            return failed
        }
        banner = failures == 0 ? ("Fetched \(wdPlural(targets.count, "repo")).", false) : ("Fetched \(targets.count - failures) of \(targets.count). \(failures) could not reach their remote.", true)
        await refreshAll()
    }

    /// Fast-forwards every clean repo that is behind its upstream. Repos with changes, or that have diverged, are left alone.
    func pullAllClean() async {
        fetchingAll = true
        defer { fetchingAll = false }
        let targets = repos.filter { id in
            guard let s = snapshots[id.id] else { return false }
            return !s.dirty && s.behind > 0 && s.ahead == 0 && s.upstream != nil
        }
        guard !targets.isEmpty else { banner = ("Nothing to pull: every clean repo is up to date.", false); return }
        let failures = await withTaskGroup(of: Bool.self) { group -> Int in
            for repo in targets { group.addTask { await WDGit.run(["pull", "--ff-only"], in: repo.url, timeout: 90).ok } }
            var failed = 0
            for await ok in group where !ok { failed += 1 }
            return failed
        }
        banner = failures == 0 ? ("Pulled \(wdPlural(targets.count, "repo")).", false) : ("Pulled \(targets.count - failures) of \(targets.count); \(failures) failed.", true)
        await refreshAll()
    }

    // MARK: Commit detail

    func loadCommitDetail() async {
        guard let repo = selected, let hash = selectedCommit else { historyDetail = ""; commitFiles = []; commitDiff = []; return }
        let head = await WDGit.run(["show", "-s", "--format=%an <%ae>%n%ad%n%n%B", "--date=format:%b %d, %Y %H:%M", hash], in: repo.url)
        let stat = await WDGit.run(["show", "--format=", "--first-parent", "-m", "--no-renames", "--numstat", hash], in: repo.url)
        guard hash == selectedCommit else { return }
        historyDetail = head.out.wdTrimmed
        commitFiles = WDGitParse.numstat(stat.out)
        if commitFile != nil, !commitFiles.contains(where: { $0.path == commitFile }) { commitFile = nil }
        await loadCommitFileDiff()
    }

    func loadCommitFileDiff() async {
        guard let repo = selected, let hash = selectedCommit else { commitDiff = []; return }
        var args = ["show", "--format=", "--first-parent", "-m", "--no-renames", hash]
        if let file = commitFile { args += ["--", file] }
        let r = await WDGit.run(args, in: repo.url)
        guard hash == selectedCommit else { return }
        let parsed = WDGit.parseDiff(r.out)
        commitDiff = parsed.lines
        commitDiffTruncated = parsed.truncated
    }

    func revert(_ hash: String) async {
        guard let repo = selected else { return }
        guard snapshot?.dirty != true else { banner = ("Commit or stash your changes before reverting.", true); return }
        busy = "Reverting…"
        defer { busy = nil }
        let r = await WDGit.run(["revert", "--no-edit", hash], in: repo.url)
        if r.ok { banner = ("Reverted. A new commit undoes \(String(hash.prefix(7))).", false) }
        else {
            _ = await WDGit.run(["revert", "--abort"], in: repo.url)
            banner = ("Could not revert cleanly (it conflicts with later changes). Nothing was changed.", true)
        }
        await refreshSelected()
        await loadHistory()
    }

    func branchFrom(_ hash: String, name: String) async {
        guard let repo = selected else { return }
        let clean = name.wdTrimmed
        let check = await WDGit.run(["check-ref-format", "--branch", clean], in: repo.url)
        guard WDGitParse.validBranchName(clean), check.ok else { banner = ("“\(clean)” isn't a valid branch name.", true); return }
        let r = await WDGit.run(["checkout", "-b", clean, hash], in: repo.url)
        banner = r.ok ? ("Created \(clean) at \(String(hash.prefix(7))).", false) : (r.combined.wdTrimmed, true)
        await refreshSelected(); await loadBranches(); await loadHistory()
    }

    // MARK: Branches

    func loadBranchInfos() async {
        guard let repo = selected else { return }
        let refs = await WDGit.run(["for-each-ref", "--sort=-committerdate", "--format=" + WDGitParse.branchFormat, "refs/heads", "refs/remotes"], in: repo.url)
        let mergedOut = await WDGit.run(["for-each-ref", "--merged=HEAD", "--format=%(refname)", "refs/heads", "refs/remotes"], in: repo.url)
        let merged = Set(mergedOut.out.split(whereSeparator: \.isNewline).map(String.init))
        branchInfos = WDGitParse.branches(refs.out, merged: merged)
    }

    func checkoutRemote(_ info: WDBranchInfo) async {
        guard let repo = selected else { return }
        if branchInfos.contains(where: { !$0.isRemote && $0.name == info.shortName }) { await checkout(info.shortName); await loadBranchInfos(); return }
        let r = await WDGit.run(["checkout", "--track", info.name], in: repo.url)
        banner = r.ok ? ("Checked out \(info.shortName), tracking \(info.name).", false) : (r.combined.wdTrimmed, true)
        selectedFile = nil
        await refreshSelected(); await loadBranches(); await loadBranchInfos()
    }

    func renameBranch(_ old: String, to new: String) async {
        guard let repo = selected else { return }
        let clean = new.wdTrimmed
        let check = await WDGit.run(["check-ref-format", "--branch", clean], in: repo.url)
        guard WDGitParse.validBranchName(clean), check.ok else { banner = ("“\(clean)” isn't a valid branch name.", true); return }
        let r = await WDGit.run(["branch", "-m", old, clean], in: repo.url)
        banner = r.ok ? ("Renamed \(old) to \(clean). Its remote branch, if any, keeps the old name until you push.", false) : (r.combined.wdTrimmed, true)
        await refreshSelected(); await loadBranches(); await loadBranchInfos()
    }

    /// Returns false when git refuses because the branch has commits that are not merged anywhere else.
    @discardableResult
    func deleteBranch(_ name: String, force: Bool) async -> Bool {
        guard let repo = selected else { return true }
        let r = await WDGit.run(["branch", force ? "-D" : "-d", name], in: repo.url)
        if r.ok { banner = ("Deleted \(name).", false) }
        else if !force && r.combined.contains("not fully merged") { return false }
        else { banner = (r.combined.wdTrimmed, true) }
        await loadBranches(); await loadBranchInfos()
        return true
    }

    func deleteRemoteBranch(_ info: WDBranchInfo) async {
        guard let repo = selected, let slash = info.name.firstIndex(of: "/") else { return }
        let remote = String(info.name[..<slash]), branch = info.shortName
        busy = "Deleting on \(remote)…"
        defer { busy = nil }
        let r = await WDGit.run(["push", remote, "--delete", branch], in: repo.url, timeout: 90)
        banner = r.ok ? ("Deleted \(branch) on \(remote).", false) : (friendlyGitError(r.combined), true)
        await loadBranchInfos()
    }

    func publishBranch(_ name: String) async {
        guard let repo = selected else { return }
        busy = "Pushing…"
        defer { busy = nil }
        let r = await WDGit.run(["push", "-u", "origin", name], in: repo.url, timeout: 90)
        banner = r.ok ? ("Pushed \(name) to origin.", false) : (friendlyGitError(r.combined), true)
        await refreshSelected(); await loadBranchInfos()
    }

    // MARK: Discard

    /// Throws away one file's uncommitted changes. Untracked and newly added files go to the Trash, so they can be recovered.
    func discard(_ change: WDGitChange) async {
        guard let repo = selected, let snap = snapshot else { return }
        let url = repo.url.appending(path: change.path)
        if change.conflicted { banner = ("Resolve the conflict in the Merge tab instead.", true); return }
        if change.untracked || change.index == "A" {
            if change.index == "A" {
                let r = await WDGit.run(snap.hasCommits ? ["restore", "--staged", "--", change.path] : ["rm", "--cached", "-q", "--", change.path], in: repo.url)
                if !r.ok { banner = (r.combined.wdTrimmed, true); return }
            }
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); banner = ("Moved \(change.path) to the Trash.", false) }
            catch { banner = ("Could not move \(change.path) to the Trash: \(error.localizedDescription)", true) }
        } else {
            let r = await WDGit.run(["restore", "--source=HEAD", "--staged", "--worktree", "--", change.path], in: repo.url)
            banner = r.ok ? ("Discarded the changes to \(change.path).", false) : (r.combined.wdTrimmed, true)
        }
        selectedFile = nil
        await refreshSelected()
    }
}

// MARK: - Shared diff view

struct WDDiffView: View {
    let lines: [WDDiffLine]
    var truncated = false
    var note: String?
    var empty = "Select a file to see what changed."

    var body: some View {
        Group {
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                Text(empty).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(line.kind))
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(background(line.kind))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if truncated {
                            Text("… diff cut for speed.").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).padding(8)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func color(_ kind: WDDiffLine.Kind) -> Color {
        switch kind {
        case .add: WDStyle.good
        case .remove: WDStyle.danger
        case .hunk: WDStyle.accent
        case .meta: WDStyle.secondary
        case .context: .primary
        }
    }
    private func background(_ kind: WDDiffLine.Kind) -> Color {
        switch kind {
        case .add: WDStyle.good.opacity(0.1)
        case .remove: WDStyle.danger.opacity(0.1)
        default: .clear
        }
    }
}

// MARK: - Dashboard (all repos at a glance)

struct WDGitDashboard: View {
    @Bindable var model: WDGitModel
    @State private var filter = Filter.all
    @State private var sort = Sort.activity
    @State private var query = ""

    enum Filter: Hashable { case all, attention, clean }
    enum Sort: Hashable { case activity, name, changes }

    private func needsAttention(_ s: WDGitSnapshot) -> Bool {
        s.dirty || s.ahead > 0 || s.behind > 0 || (s.upstream == nil && s.remoteURL != nil && s.hasCommits)
    }

    private var shown: [WDRepo] {
        var list = model.repos.filter { repo in
            guard let s = model.snapshots[repo.id] else { return filter == .all }
            switch filter {
            case .all: break
            case .attention: if !needsAttention(s) { return false }
            case .clean: if needsAttention(s) { return false }
            }
            return query.isEmpty || repo.name.localizedCaseInsensitiveContains(query) || (s.branch ?? "").localizedCaseInsensitiveContains(query)
        }
        switch sort {
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .changes: list.sort { (model.snapshots[$0.id]?.changes.count ?? 0) > (model.snapshots[$1.id]?.changes.count ?? 0) }
        case .activity: list.sort { (model.summaries[$0.id]?.lastDate ?? .distantPast) > (model.summaries[$1.id]?.lastDate ?? .distantPast) }
        }
        return list
    }

    var body: some View {
        let all = model.repos.compactMap { model.snapshots[$0.id] }
        let dirty = all.filter(\.dirty).count
        let toPush = all.filter { $0.ahead > 0 }.count
        let behind = all.filter { $0.behind > 0 }.count
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("\(wdPlural(model.repos.count, "repo")) · \(dirty) with changes · \(toPush) to push · \(behind) behind")
                    .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    .accessibilityIdentifier("git-dash-summary")
                Spacer(minLength: 4)
                if model.fetchingAll { ProgressView().controlSize(.small) }
                WDButton(title: "Fetch All", symbol: "arrow.triangle.2.circlepath", id: "git-fetch-all") { Task { await model.fetchAll() } }
                WDButton(title: "Pull Clean", symbol: "arrow.down.circle", id: "git-pull-all") { Task { await model.pullAllClean() } }
                    .help("Fast-forward every repo that has no changes and is behind its remote")
            }
            .disabled(model.fetchingAll)
            HStack(spacing: 8) {
                WDSegmented(options: [(Filter.all, "All"), (.attention, "Needs attention"), (.clean, "Clean")], selection: $filter, identifier: "git-dash-filter")
                WDSegmented(options: [(Sort.activity, "Recent"), (.name, "Name"), (.changes, "Changes")], selection: $sort, identifier: "git-dash-sort")
                WDField(prompt: "Filter repos", text: $query, identifier: "git-dash-search").frame(maxWidth: 180)
                Spacer(minLength: 0)
            }
            if shown.isEmpty {
                WDEmpty(symbol: "checkmark.seal", title: filter == .attention ? "Everything is in order" : "No repositories match",
                        message: filter == .attention ? "No uncommitted changes, nothing to push and nothing behind." : "Try another filter.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 8, alignment: .top)], spacing: 8) {
                        ForEach(shown) { repo in card(repo) }
                    }
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func card(_ repo: WDRepo) -> some View {
        let snap = model.snapshots[repo.id]
        let sum = model.summaries[repo.id]
        let modified = snap?.changes.filter { !$0.untracked && !$0.staged || ($0.staged && $0.work != " ") }.count ?? 0
        let staged = snap?.stagedCount ?? 0
        let untracked = snap?.changes.filter(\.untracked).count ?? 0
        return Button {
            model.showDashboard = false
            model.selectedID = repo.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: snap.map(needsAttention) == true ? "circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 9)).foregroundStyle(snap.map(needsAttention) == true ? WDStyle.warn : WDStyle.good)
                    Text(repo.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    if let branch = snap?.branch {
                        Label(branch, systemImage: "arrow.triangle.branch").font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WDStyle.secondary).lineLimit(1).labelStyle(.titleAndIcon)
                    }
                }
                HStack(spacing: 4) {
                    if let snap {
                        if snap.changes.contains(where: \.conflicted) { WDBadge(text: "conflicts", tint: WDStyle.danger) }
                        if modified > 0 { WDBadge(text: "\(modified) modified", tint: WDStyle.warn) }
                        if staged > 0 { WDBadge(text: "\(staged) staged", tint: WDStyle.accent) }
                        if untracked > 0 { WDBadge(text: "\(untracked) new", tint: WDStyle.good) }
                        if snap.ahead > 0 { WDBadge(text: "↑\(snap.ahead)", tint: WDStyle.accent) }
                        if snap.behind > 0 { WDBadge(text: "↓\(snap.behind)", tint: WDStyle.warn) }
                        if snap.remoteURL == nil { WDBadge(text: "no remote", tint: .secondary) }
                        else if snap.upstream == nil && snap.hasCommits { WDBadge(text: "not pushed", tint: WDStyle.warn) }
                        if !needsAttention(snap) { Text("Clean").font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
                    }
                    if let sum, sum.stashes > 0 { WDBadge(text: "\(sum.stashes) stash", tint: .purple) }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 18, alignment: .leading)
                if let sum, !sum.lastSubject.isEmpty {
                    Text(sum.lastSubject).font(.system(size: 11.5)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(sum.lastHash).font(.system(size: 10.5, design: .monospaced))
                        Text("·")
                        Text(sum.lastAuthor).lineLimit(1)
                        if let d = sum.lastDate { Text("·"); Text(wdRelative(d)) }
                        Spacer(minLength: 0)
                        Text(sum.branches == 1 ? "1 branch" : "\(sum.branches) branches")
                    }
                    .font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
                } else if snap?.hasCommits == false {
                    Text("No commits yet").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(repo.name)
        .accessibilityIdentifier("git-card-" + repo.name)
    }
}

// MARK: - History with graph

struct WDGitHistoryView: View {
    @Bindable var model: WDGitModel
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var branchName = ""
    @State private var branching = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 6) {
                HStack {
                    WDSegmented(options: [(true, "All branches"), (false, "This branch")], selection: $model.graphAllBranches, identifier: "git-graph-scope")
                    Spacer()
                }
                graph
            }
            detail.frame(width: windowed ? 380 : 300)
        }
        .frame(maxHeight: .infinity)
        .task { await model.loadHistory() }
        .onChange(of: model.graphAllBranches) { Task { await model.loadHistory() } }
    }

    private var graph: some View {
        let lanes = min(max(model.graphRows.map(\.laneCount).max() ?? 1, 1), 10)
        let width = CGFloat(lanes) * WDGraphStyle.laneWidth + 6
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.graphRows) { row in
                    Button { model.selectedCommit = row.commit.hash } label: {
                        HStack(spacing: 4) {
                            WDGraphCell(row: row, width: width)
                            ForEach(row.commit.refs.prefix(3), id: \.self) { WDRefBadge(ref: $0) }
                            Text(row.commit.subject).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(wdRelative(row.commit.date)).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
                        }
                        .padding(.horizontal, 4)
                        .frame(height: WDGraphStyle.rowHeight)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(model.selectedCommit == row.commit.hash ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.commit.subject)
                    .accessibilityIdentifier("git-commit-" + row.commit.short)
                }
                if model.graphRows.isEmpty { Text("No commits yet.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(20) }
            }
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("git-graph")
    }

    @ViewBuilder private var detail: some View {
        if let hash = model.selectedCommit {
            VStack(spacing: 6) {
                ScrollView {
                    Text(model.historyDetail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 110)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                HStack(spacing: 5) {
                    WDButton(title: "Copy Hash", symbol: "doc.on.doc", id: "git-copy-hash") { wdCopy(hash, navigation, message: "Hash copied") }
                    WDButton(title: "Branch…", symbol: "arrow.triangle.branch", id: "git-branch-here") { branching = true }
                        .popover(isPresented: $branching) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("New branch at \(String(hash.prefix(7)))").font(.headline)
                                WDField(prompt: "feature/name", text: $branchName, mono: true, identifier: "git-branch-here-name").frame(width: 220)
                                    .onSubmit { make(hash) }
                                HStack { Spacer(); WDButton(title: "Create", prominent: true) { make(hash) } }
                            }
                            .padding(14)
                        }
                    WDButton(title: "Revert", symbol: "arrow.uturn.backward", tint: WDStyle.danger, id: "git-revert") {
                        wdConfirm(navigation, windowed: windowed, title: "Revert \(String(hash.prefix(7)))?",
                                  message: "This adds a new commit that undoes it. History is not rewritten.", confirmTitle: "Revert") {
                            Task { await model.revert(hash) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .disabled(model.busy != nil)
                filesList
                WDDiffView(lines: model.commitDiff, truncated: model.commitDiffTruncated, empty: "No textual changes in this commit.")
                    .accessibilityIdentifier("git-commit-diff")
            }
        } else {
            Text("Select a commit").foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var filesList: some View {
        ScrollView {
            VStack(spacing: 1) {
                fileRow(path: nil, title: "All files (\(model.commitFiles.count))", added: model.commitFiles.reduce(0) { $0 + ($1.added ?? 0) }, removed: model.commitFiles.reduce(0) { $0 + ($1.removed ?? 0) })
                ForEach(model.commitFiles) { f in fileRow(path: f.path, title: f.path, added: f.added, removed: f.removed) }
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 118)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func fileRow(path: String?, title: String, added: Int?, removed: Int?) -> some View {
        Button { model.commitFile = path } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11.5, weight: path == nil ? .semibold : .regular)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 2)
                if let added { Text("+\(added)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.good) }
                if let removed { Text("−\(removed)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.danger) }
                if added == nil && path != nil { Text("binary").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary) }
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(model.commitFile == path ? WDStyle.accent.opacity(0.2) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("git-cfile-" + (path ?? "all"))
    }

    private func make(_ hash: String) {
        let name = branchName
        branchName = ""; branching = false
        Task { await model.branchFrom(hash, name: name) }
    }
}

// MARK: - Branches

struct WDGitBranchesView: View {
    @Bindable var model: WDGitModel
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var renaming: String?
    @State private var newName = ""
    @State private var showRemote = true

    private var locals: [WDBranchInfo] { model.branchInfos.filter { !$0.isRemote } }
    private var remotes: [WDBranchInfo] { model.branchInfos.filter(\.isRemote) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    WDLabel("Local · \(locals.count)")
                    Spacer()
                    let stale = locals.filter { $0.merged && !$0.isCurrent }
                    if !stale.isEmpty {
                        WDButton(title: "Delete \(stale.count) merged", symbol: "trash", tint: WDStyle.danger, id: "git-delete-merged") {
                            wdConfirm(navigation, windowed: windowed, title: "Delete \(stale.count == 1 ? "1 merged branch" : "\(stale.count) merged branches")?",
                                      message: stale.map(\.name).joined(separator: ", ") + "\n\nTheir commits are already in your current branch, so no work is lost.",
                                      confirmTitle: "Delete") {
                                Task { for b in stale { await model.deleteBranch(b.name, force: false) } }
                            }
                        }
                    }
                }
                ForEach(locals) { row($0) }
                if !remotes.isEmpty {
                    Button { showRemote.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showRemote ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                            WDLabel("Remote · \(remotes.count)")
                        }
                    }
                    .buttonStyle(.plain).padding(.top, 6)
                    if showRemote { ForEach(remotes) { row($0) } }
                }
                if model.branchInfos.isEmpty { Text("No branches yet. Make a first commit.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(20) }
            }
            .padding(.bottom, 6)
        }
        .scrollIndicators(.never)
        .task { await model.loadBranchInfos() }
    }

    private func row(_ b: WDBranchInfo) -> some View {
        let publishable = !b.isRemote && b.upstream == nil && model.snapshot?.remoteURL != nil
        return HStack(spacing: 8) {
            Image(systemName: b.isCurrent ? "checkmark.circle.fill" : (b.isRemote ? "cloud" : "arrow.triangle.branch"))
                .font(.system(size: 12)).foregroundStyle(b.isCurrent ? WDStyle.accent : WDStyle.tertiary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(b.name).font(.system(size: 12.5, weight: b.isCurrent ? .semibold : .medium)).lineLimit(1)
                    if b.ahead > 0 { WDBadge(text: "↑\(b.ahead)", tint: WDStyle.accent) }
                    if b.behind > 0 { WDBadge(text: "↓\(b.behind)", tint: WDStyle.warn) }
                    if b.gone { WDBadge(text: "remote gone", tint: WDStyle.danger) }
                    if b.merged && !b.isCurrent { WDBadge(text: "merged", tint: WDStyle.good) }
                    if publishable { WDBadge(text: "not pushed", tint: WDStyle.warn) }
                }
                Text("\(b.subject) · \(wdRelative(b.date))").font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if renaming == b.name {
                WDField(prompt: "New name", text: $newName, mono: true, identifier: "git-rename-field").frame(width: 150)
                    .onSubmit { let old = b.name, new = newName; renaming = nil; Task { await model.renameBranch(old, to: new) } }
            } else {
                actions(b, publishable: publishable)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("git-branch-" + b.name)
    }

    @ViewBuilder private func actions(_ b: WDBranchInfo, publishable: Bool) -> some View {
        HStack(spacing: 4) {
            if !b.isCurrent {
                WDButton(title: "Switch", id: "git-switch-" + b.name) { Task { b.isRemote ? await model.checkoutRemote(b) : await model.checkout(b.name); await model.loadBranchInfos() } }
                if !b.isRemote {
                    WDButton(title: "Merge", id: "git-merge-" + b.name) {
                        wdConfirm(navigation, windowed: windowed, title: "Merge \(b.name) into \(model.snapshot?.branch ?? "this branch")?",
                                  message: "If the merge conflicts, you can resolve it in the Merge tab or abort it.", confirmTitle: "Merge") {
                            Task { await model.merge(b.name); await model.loadBranchInfos() }
                        }
                    }
                }
            }
            if publishable { WDIconButton(symbol: "arrow.up.circle", label: "Push \(b.name)") { Task { await model.publishBranch(b.name) } } }
            Menu {
                if !b.isRemote { Button("Rename…") { newName = b.name; renaming = b.name } }
                Button("Copy Name") { wdCopy(b.name, navigation, message: "Name copied") }
                if !b.isCurrent {
                    Divider()
                    Button(b.isRemote ? "Delete on Remote…" : "Delete…", role: .destructive) { confirmDelete(b) }
                }
            } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26) }
            .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More for \(b.name)").accessibilityIdentifier("git-branch-more-" + b.name)
        }
    }

    private func confirmDelete(_ b: WDBranchInfo) {
        if b.isRemote {
            wdConfirm(navigation, windowed: windowed, title: "Delete \(b.name) on the remote?",
                      message: "This removes the branch from the server for everyone. Local copies are not touched.", confirmTitle: "Delete on Remote") {
                Task { await model.deleteRemoteBranch(b) }
            }
            return
        }
        wdConfirm(navigation, windowed: windowed, title: "Delete \(b.name)?",
                  message: b.merged ? "Its commits are already in your current branch." : "Git will check that its work is merged first.", confirmTitle: "Delete") {
            Task {
                let done = await model.deleteBranch(b.name, force: false)
                if !done {
                    wdConfirm(navigation, windowed: windowed, title: "\(b.name) has unmerged commits",
                              message: "Deleting it now loses those commits (you can only get them back through the reflog). Delete anyway?", confirmTitle: "Delete Anyway") {
                        Task { await model.deleteBranch(b.name, force: true) }
                    }
                }
            }
        }
    }
}
