import Foundation
import Observation

struct WDRepo: Identifiable, Hashable, Sendable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

struct WDGitChange: Identifiable, Hashable, Sendable {
    var path: String
    var index: Character
    var work: Character
    var id: String { path }
    var untracked: Bool { index == "?" }
    var conflicted: Bool { index == "U" || work == "U" || (index == "A" && work == "A") || (index == "D" && work == "D") }
    var staged: Bool { index != " " && index != "?" && index != "!" }
    /// The single letter shown in the list.
    var letter: String {
        if untracked { return "U" }
        if conflicted { return "!" }
        let c = index != " " ? index : work
        return String(c)
    }
}

struct WDGitSnapshot: Sendable {
    var branch: String?
    var upstream: String?
    var ahead = 0
    var behind = 0
    var changes: [WDGitChange] = []
    var hasCommits = true
    var detached = false
    var remoteURL: String?
    var stagedCount: Int { changes.filter(\.staged).count }
    var dirty: Bool { !changes.isEmpty }
}

struct WDCommit: Identifiable, Hashable, Sendable {
    var hash: String
    var date: String
    var author: String
    var subject: String
    var files = 0
    var added = 0
    var removed = 0
    var filePaths: [String] = []
    var id: String { hash }
}

struct WDDiffLine: Identifiable, Sendable {
    enum Kind { case add, remove, hunk, meta, context }
    let id: Int
    let kind: Kind
    let text: String
}

enum WDGit {
    static func run(_ args: [String], in repo: URL, timeout: TimeInterval = 40) async -> WDResult {
        await WDShell.run("git", ["-c", "core.quotepath=false", "-c", "color.ui=never"] + args, in: repo, timeout: timeout)
    }

    static func isRepo(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: ".git").path)
    }

    static func snapshot(_ repo: URL) async -> WDGitSnapshot {
        var snap = WDGitSnapshot()
        let status = await run(["status", "--porcelain=v1", "-b", "-z", "--untracked-files=all"], in: repo)
        let entries = status.out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var i = 0
        while i < entries.count {
            let entry = entries[i]
            if entry.hasPrefix("## ") {
                parseBranch(String(entry.dropFirst(3)), into: &snap)
            } else if entry.count > 3 {
                let chars = Array(entry)
                let x = chars[0], y = chars[1]
                let path = String(entry.dropFirst(3))
                snap.changes.append(WDGitChange(path: path, index: x, work: y))
                if x == "R" || x == "C" { i += 1 }   // the original path follows
            }
            i += 1
        }
        let head = await run(["rev-parse", "--verify", "-q", "HEAD"], in: repo)
        snap.hasCommits = head.ok
        let remote = await run(["config", "--get", "remote.origin.url"], in: repo)
        if remote.ok { snap.remoteURL = remote.out.wdTrimmed }
        return snap
    }

    private static func parseBranch(_ text: String, into snap: inout WDGitSnapshot) {
        var head = text
        if let bracket = text.range(of: " [") {
            head = String(text[..<bracket.lowerBound])
            let info = text[bracket.upperBound...].dropLast()
            for part in info.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces)
                if p.hasPrefix("ahead ") { snap.ahead = Int(p.dropFirst(6)) ?? 0 }
                if p.hasPrefix("behind ") { snap.behind = Int(p.dropFirst(7)) ?? 0 }
            }
        }
        if head.hasPrefix("No commits yet on ") {
            snap.branch = String(head.dropFirst("No commits yet on ".count))
        } else if head.hasPrefix("HEAD (no branch)") {
            snap.detached = true
            snap.branch = "detached HEAD"
        } else if let dots = head.range(of: "...") {
            snap.branch = String(head[..<dots.lowerBound])
            snap.upstream = String(head[dots.upperBound...])
        } else {
            snap.branch = head
        }
    }

    /// Parses a unified diff into coloured lines. Long diffs are cut so the view stays fast.
    static func parseDiff(_ text: String, limit: Int = 2500) -> (lines: [WDDiffLine], truncated: Bool) {
        var lines: [WDDiffLine] = []
        var truncated = false
        for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if n >= limit { truncated = true; break }
            let s = String(raw)
            let kind: WDDiffLine.Kind
            if s.hasPrefix("+++") || s.hasPrefix("---") || s.hasPrefix("diff ") || s.hasPrefix("index ") || s.hasPrefix("new file") || s.hasPrefix("deleted file") || s.hasPrefix("similarity") || s.hasPrefix("rename ") { kind = .meta }
            else if s.hasPrefix("@@") { kind = .hunk }
            else if s.hasPrefix("+") { kind = .add }
            else if s.hasPrefix("-") { kind = .remove }
            else { kind = .context }
            lines.append(WDDiffLine(id: n, kind: kind, text: s))
        }
        return (lines, truncated)
    }

    /// `owner/repo` for a GitHub remote, in either https or ssh form.
    static func githubSlug(_ remote: String?) -> String? {
        guard var r = remote?.wdTrimmed, !r.isEmpty else { return nil }
        if r.hasSuffix(".git") { r.removeLast(4) }
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/", "git://github.com/"] where r.hasPrefix(prefix) {
            let slug = String(r.dropFirst(prefix.count))
            return slug.split(separator: "/").count == 2 ? slug : nil
        }
        if r.contains("@github.com/"), let range = r.range(of: "@github.com/") {   // token-in-URL form; the token is never kept
            let slug = String(r[range.upperBound...])
            return slug.split(separator: "/").count == 2 ? slug : nil
        }
        return nil
    }

    /// Files that must not be committed by accident.
    static func risky(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        let lower = name.lowercased()
        if lower == ".env" || (lower.hasPrefix(".env.") && !["example", "sample", "template", "defaults"].contains(where: { lower.hasSuffix($0) })) {
            return "\(path) holds secrets (API keys). Add it to .gitignore instead."
        }
        if ["id_rsa", "id_ed25519", "id_ecdsa"].contains(lower) || lower.hasSuffix(".pem") || lower.hasSuffix(".p12") || lower.hasSuffix(".key") {
            return "\(path) looks like a private key."
        }
        if path.hasPrefix("node_modules/") || path.contains("/node_modules/") {
            return "\(path) is inside node_modules, which should be ignored."
        }
        if lower == ".ds_store" { return nil }
        return nil
    }
}

// MARK: - Model

struct WDWeekRepo: Identifiable, Sendable {
    var repo: WDRepo
    var commits: [WDCommit]
    var id: String { repo.id }
    var files: Int { Set(commits.flatMap { $0.filePaths }).count }
    var added: Int { commits.reduce(0) { $0 + $1.added } }
    var removed: Int { commits.reduce(0) { $0 + $1.removed } }
}

@MainActor
@Observable
final class WDGitModel {
    static let shared = WDGitModel()

    var repos: [WDRepo] = []
    var snapshots: [String: WDGitSnapshot] = [:]
    var selectedID: String? { didSet { if oldValue != selectedID { selectionChanged() } } }
    var selectedFile: String? { didSet { if oldValue != selectedFile { Task { await loadDiff() } } } }
    var diff: [WDDiffLine] = []
    var diffTruncated = false
    var diffNote: String?
    var commitMessage = ""
    var busy: String?
    var banner: (text: String, error: Bool)?
    var history: [WDCommit] = []
    var branches: [String] = []
    var historyDetail: String = ""
    var selectedCommit: String? { didSet { if oldValue != selectedCommit { Task { await loadCommitDetail() } } } }
    var prState: String?
    var prURL: URL?
    var week: [WDWeekRepo] = []
    /// The all-repositories overview shows instead of one repo's tabs.
    var showDashboard = true
    var summaries: [String: WDRepoSummary] = [:]
    var fetchingAll = false
    var graphRows: [WDGraphRow] = []
    var graphAllBranches = true
    var commitFiles: [WDCommitFile] = []
    var commitFile: String? { didSet { if oldValue != commitFile { Task { await loadCommitFileDiff() } } } }
    var commitDiff: [WDDiffLine] = []
    var commitDiffTruncated = false
    var branchInfos: [WDBranchInfo] = []
    var weekDays = 7
    var weekMineOnly = true
    var weekLoading = false
    var userEmail = ""
    var scanned = false
    var stashes: [WDStash] = []
    var selectedStash: String?
    var stashDiff: [WDDiffLine] = []
    var mergeInProgress = false
    var mergingBranch = ""
    var conflictFiles: [String] = []
    var selectedConflict: String?
    var conflictSegments: [WDConflictSegment] = []
    private var refreshTask: Task<Void, Never>?

    var selected: WDRepo? { repos.first { $0.id == selectedID } }
    var snapshot: WDGitSnapshot? { selectedID.flatMap { snapshots[$0] } }

    func reload() async {
        let roots = WDWorkspace.shared.folders
        let found = await Task.detached { WDWorkspace.discoverProjects(in: roots, marker: { WDGit.isRepo($0) }).map { WDRepo(url: $0) } }.value
        repos = found
        scanned = true
        if selectedID == nil || !found.contains(where: { $0.id == selectedID }) {
            let remembered = WDPrefs.shared.string("git.repo")
            selectedID = found.first(where: { $0.id == remembered })?.id ?? found.first?.id
        }
        await refreshAll()
    }

    func refreshAll() async {
        let list = repos
        await withTaskGroup(of: (String, WDGitSnapshot).self) { group in
            for repo in list { group.addTask { (repo.id, await WDGit.snapshot(repo.url)) } }
            for await (id, snap) in group { snapshots[id] = snap }
        }
        if let repo = selected {
            if let file = selectedFile, snapshots[repo.id]?.changes.contains(where: { $0.path == file }) != true { selectedFile = nil }
            if selectedFile == nil { selectedFile = snapshots[repo.id]?.changes.first?.path }
            await loadBranches()
        }
        await loadSummaries()
    }

    func refreshSelected() async {
        guard let repo = selected else { return }
        snapshots[repo.id] = await WDGit.snapshot(repo.url)
        if let file = selectedFile, snapshots[repo.id]?.changes.contains(where: { $0.path == file }) != true { selectedFile = nil }
        if selectedFile == nil { selectedFile = snapshot?.changes.first?.path }
        await loadDiff()
    }

    private func selectionChanged() {
        WDPrefs.shared.set(selectedID, for: "git.repo")
        selectedFile = nil
        diff = []; history = []; graphRows = []; selectedCommit = nil; historyDetail = ""; commitFiles = []; commitDiff = []; branchInfos = []; prState = nil; prURL = nil; banner = nil
        Task {
            await refreshSelected()
            await loadBranches()
            await loadPR()
        }
    }

    func loadBranches() async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["for-each-ref", "--format=%(refname:short)", "--sort=-committerdate", "refs/heads"], in: repo.url)
        branches = r.out.split(whereSeparator: \.isNewline).map(String.init)
        if userEmail.isEmpty {
            userEmail = (await WDGit.run(["config", "user.email"], in: repo.url)).out.wdTrimmed
        }
    }

    // MARK: Diff

    func loadDiff() async {
        guard let repo = selected, let file = selectedFile, let snap = snapshots[repo.id],
              let change = snap.changes.first(where: { $0.path == file }) else { diff = []; diffNote = nil; return }
        var result: WDResult
        if change.untracked {
            let size = (try? FileManager.default.attributesOfItem(atPath: repo.url.appending(path: file).path)[.size] as? Int) ?? 0
            if size > 512_000 { diff = []; diffNote = "New file (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))): too large to preview."; return }
            result = await WDGit.run(["diff", "--no-index", "--", "/dev/null", file], in: repo.url)
        } else if snap.hasCommits {
            result = await WDGit.run(["diff", "HEAD", "--", file], in: repo.url)
        } else {
            result = await WDGit.run(["diff", "--cached", "--", file], in: repo.url)
        }
        guard file == selectedFile else { return }
        if result.out.contains("Binary files") || result.out.contains("GIT binary patch") {
            diff = []; diffNote = "Binary file: no text diff."; diffTruncated = false
            return
        }
        let parsed = WDGit.parseDiff(result.out)
        diff = parsed.lines
        diffTruncated = parsed.truncated
        diffNote = parsed.lines.isEmpty ? "No textual changes (mode or empty file)." : nil
    }

    // MARK: Staging

    func toggleStage(_ change: WDGitChange) async {
        guard let repo = selected, let snap = snapshot else { return }
        let args: [String]
        if change.staged {
            args = snap.hasCommits ? ["restore", "--staged", "--", change.path] : ["rm", "--cached", "-q", "--", change.path]
        } else {
            args = ["add", "--", change.path]
        }
        let r = await WDGit.run(args, in: repo.url)
        if !r.ok { banner = (r.combined.wdTrimmed, true) }
        await refreshSelected()
    }

    func stageAll() async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["add", "-A"], in: repo.url)
        if !r.ok { banner = (r.combined.wdTrimmed, true) }
        await refreshSelected()
    }

    func unstageAll() async {
        guard let repo = selected, let snap = snapshot else { return }
        let r = await WDGit.run(snap.hasCommits ? ["reset", "-q"] : ["rm", "-r", "--cached", "-q", "."], in: repo.url)
        if !r.ok { banner = (r.combined.wdTrimmed, true) }
        await refreshSelected()
    }

    // MARK: Commit & push

    /// A message built from the changed file names, as a starting point.
    func suggestMessage() -> String {
        guard let snap = snapshot else { return "" }
        let chosen = snap.stagedCount > 0 ? snap.changes.filter(\.staged) : snap.changes
        let names = chosen.map { ($0.path as NSString).lastPathComponent }
        guard !names.isEmpty else { return "" }
        let verb: String
        if chosen.allSatisfy({ $0.untracked || $0.index == "A" }) { verb = "Add" }
        else if chosen.allSatisfy({ $0.index == "D" || $0.work == "D" }) { verb = "Remove" }
        else { verb = "Update" }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(verb) \(shown) and \(names.count - 3) more" : "\(verb) \(shown)"
    }

    func commit(push: Bool) async {
        guard let repo = selected, let snap = snapshot else { return }
        let message = commitMessage.wdTrimmed
        guard !message.isEmpty else { banner = ("Write a commit message first.", true); return }
        guard snap.dirty else { banner = ("Nothing to commit.", true); return }
        if snap.changes.contains(where: \.conflicted) { banner = ("Resolve the merge conflicts first.", true); return }
        let willCommit = snap.stagedCount > 0 ? snap.changes.filter(\.staged) : snap.changes
        if let problem = willCommit.compactMap({ WDGit.risky($0.path) }).first {
            banner = ("Not committed. " + problem, true)
            return
        }
        busy = "Committing…"
        defer { busy = nil }
        if snap.stagedCount == 0 {
            let add = await WDGit.run(["add", "-A"], in: repo.url)
            guard add.ok else { banner = (add.combined.wdTrimmed, true); return }
        }
        let commit = await WDGit.run(["commit", "-m", message], in: repo.url)
        guard commit.ok else {
            banner = (commit.combined.wdTrimmed.isEmpty ? "git commit failed." : commit.combined.wdTrimmed, true)
            await refreshSelected()
            return
        }
        commitMessage = ""
        if push {
            busy = "Pushing…"
            let result = await pushNow(repo: repo, snap: snapshot ?? snap)
            banner = (result.ok ? "Committed and pushed." : "Committed, but the push failed: " + friendlyGitError(result.combined), !result.ok)
        } else {
            banner = ("Committed.", false)
        }
        await refreshSelected()
        await loadPR()
    }

    private func pushNow(repo: WDRepo, snap: WDGitSnapshot) async -> WDResult {
        if snap.upstream == nil {
            return await WDGit.run(["push", "-u", "origin", "HEAD"], in: repo.url, timeout: 90)
        }
        return await WDGit.run(["push"], in: repo.url, timeout: 90)
    }

    func push() async {
        guard let repo = selected, let snap = snapshot else { return }
        busy = "Pushing…"
        defer { busy = nil }
        let r = await pushNow(repo: repo, snap: snap)
        banner = (r.ok ? "Pushed." : friendlyGitError(r.combined), !r.ok)
        await refreshSelected()
        await loadPR()
    }

    func pull() async {
        guard let repo = selected else { return }
        busy = "Pulling…"
        defer { busy = nil }
        let r = await WDGit.run(["pull", "--ff-only"], in: repo.url, timeout: 90)
        banner = (r.ok ? (r.out.contains("Already up to date") ? "Already up to date." : "Pulled the latest changes.") : friendlyGitError(r.combined), !r.ok)
        await refreshSelected()
    }

    func fetch() async {
        guard let repo = selected else { return }
        busy = "Fetching…"
        defer { busy = nil }
        let r = await WDGit.run(["fetch", "--prune"], in: repo.url, timeout: 90)
        banner = r.ok ? ("Fetched.", false) : (friendlyGitError(r.combined), true)
        await refreshSelected()
    }

    func checkout(_ branch: String) async {
        guard let repo = selected else { return }
        let r = await WDGit.run(["checkout", branch], in: repo.url)
        banner = r.ok ? ("Switched to \(branch).", false) : (r.combined.wdTrimmed, true)
        selectedFile = nil
        await refreshSelected()
        await loadBranches()
        await loadPR()
    }

    func createBranch(_ name: String) async {
        guard let repo = selected else { return }
        let clean = name.wdTrimmed
        let check = await WDGit.run(["check-ref-format", "--branch", clean], in: repo.url)
        guard !clean.isEmpty, check.ok else { banner = ("“\(clean)” isn't a valid branch name.", true); return }
        let r = await WDGit.run(["checkout", "-b", clean], in: repo.url)
        banner = r.ok ? ("Created and switched to \(clean).", false) : (r.combined.wdTrimmed, true)
        await refreshSelected()
        await loadBranches()
        await loadPR()
    }

    func friendlyGitError(_ text: String) -> String {
        let t = text.wdTrimmed
        if t.contains("non-fast-forward") || t.contains("fetch first") || t.contains("rejected") { return "The remote has newer commits. Pull first, then push again." }
        if t.contains("Authentication failed") || t.contains("could not read Username") || t.contains("Permission denied") { return "GitHub refused the sign-in. Check your credentials (gh auth login or your SSH key)." }
        if t.contains("no upstream") || t.contains("does not appear to be a git repository") || t.contains("No configured push destination") { return "No remote is set up for this repo yet." }
        if t.contains("Not possible to fast-forward") || t.contains("diverged") { return "Your branch and the remote have diverged. Resolve this in a terminal with a merge or rebase." }
        return t.isEmpty ? "The git command failed." : String(t.suffix(400))
    }

    // MARK: PR

    func loadPR() async {
        prState = nil; prURL = nil
        guard let repo = selected, let snap = snapshot, let branch = snap.branch, !snap.detached else { return }
        guard WDGit.githubSlug(snap.remoteURL) != nil, snap.upstream != nil, let gh = WDShell.which("gh") else { return }
        let r = await WDShell.run(gh, ["pr", "view", branch, "--json", "url,state,number"], in: repo.url, timeout: 12)
        guard r.ok, let data = r.out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlString = obj["url"] as? String, let url = URL(string: urlString), url.host == "github.com" else { return }
        let state = (obj["state"] as? String ?? "").capitalized
        prState = "PR #\(obj["number"] as? Int ?? 0) · \(state)"
        prURL = url
    }

    func openPullRequest() async {
        guard let repo = selected, let snap = snapshot else { return }
        if let prURL { wdOpen(prURL); return }
        guard let slug = WDGit.githubSlug(snap.remoteURL) else { banner = ("This repo's remote isn't on GitHub.", true); return }
        guard let branch = snap.branch, !snap.detached else { banner = ("Switch to a branch first.", true); return }
        let headRef = await WDGit.run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: repo.url)
        var base = headRef.ok ? headRef.out.wdTrimmed.replacingOccurrences(of: "origin/", with: "") : "main"
        if base.isEmpty { base = "main" }
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s }
        let urlString = branch == base
            ? "https://github.com/\(slug)/pulls"
            : "https://github.com/\(slug)/compare/\(enc(base))...\(enc(branch))?expand=1"
        if let url = URL(string: urlString) {
            if snap.upstream == nil && branch != base { banner = ("Opened the PR page. Push the branch first so GitHub can see it.", false) }
            wdOpen(url)
        }
    }

    func openRepoOnGitHub() {
        guard let slug = WDGit.githubSlug(snapshot?.remoteURL), let url = URL(string: "https://github.com/\(slug)") else { return }
        wdOpen(url)
    }

    // MARK: History

    func loadHistory() async {
        guard let repo = selected, snapshot?.hasCommits != false else { history = []; graphRows = []; return }
        var args = ["log", "--topo-order", "-n", "400", "--format=" + WDGraph.format]
        args += graphAllBranches ? ["--branches", "--remotes", "--tags", "HEAD"] : ["HEAD"]
        let r = await WDGit.run(args, in: repo.url, timeout: 40)
        let commits = WDGraph.parse(r.out)
        graphRows = WDGraph.layout(commits)
        if selectedCommit == nil || !commits.contains(where: { $0.hash == selectedCommit }) { selectedCommit = commits.first?.hash }
    }

    // MARK: Weekly summary

    func loadWeek() async {
        weekLoading = true
        defer { weekLoading = false }
        let since = "\(weekDays).days.ago"
        let mine = weekMineOnly
        var out: [WDWeekRepo] = []
        for repo in repos {
            var args = ["log", "--since=\(since)", "--no-merges", "--date=short", "--numstat", "--pretty=format:@@%h%x1f%ad%x1f%an%x1f%s"]
            if mine {
                let email = (await WDGit.run(["config", "user.email"], in: repo.url)).out.wdTrimmed
                if !email.isEmpty { args.append("--author=" + email) }
            }
            let r = await WDGit.run(args, in: repo.url, timeout: 40)
            let commits = Self.parseNumstatLog(r.out)
            if !commits.isEmpty { out.append(WDWeekRepo(repo: repo, commits: commits)) }
        }
        week = out
    }

    nonisolated static func parseNumstatLog(_ text: String) -> [WDCommit] {
        var commits: [WDCommit] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("@@") {
                let p = line.dropFirst(2).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                guard p.count >= 4 else { continue }
                commits.append(WDCommit(hash: p[0], date: p[1], author: p[2], subject: p[3]))
            } else if !commits.isEmpty {
                let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard p.count == 3 else { continue }
                var c = commits.removeLast()
                c.files += 1
                c.added += Int(p[0]) ?? 0
                c.removed += Int(p[1]) ?? 0
                c.filePaths.append(p[2])
                commits.append(c)
            }
        }
        return commits
    }

    func weekMarkdown() -> String {
        let end = Date.now
        let start = Calendar.current.date(byAdding: .day, value: -weekDays, to: end) ?? end
        let f = DateFormatter(); f.dateFormat = "MMM d"
        var md = "# What changed, \(f.string(from: start)) – \(f.string(from: end))\n"
        if week.isEmpty { return md + "\nNo commits in this period.\n" }
        let total = week.reduce(0) { $0 + $1.commits.count }
        md += "\n\(total) commit\(total == 1 ? "" : "s") across \(week.count) repo\(week.count == 1 ? "" : "s").\n"
        for entry in week {
            md += "\n## \(entry.repo.name)\n\(wdPlural(entry.commits.count, "commit")) · \(wdPlural(entry.files, "file")) · +\(entry.added) −\(entry.removed)\n\n"
            for c in entry.commits { md += "- \(c.date) \(c.subject) (\(c.hash))\n" }
        }
        return md
    }
}
