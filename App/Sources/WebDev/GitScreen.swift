import AppKit
import SwiftUI

enum WDGitTab: String { case changes, history, branches, stash, merge, week }

struct WDGitScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDGitModel.shared
    @State private var workspace = WDWorkspace.shared
    @State private var tab: WDGitTab = .changes
    @State private var newBranch = ""
    @State private var creatingBranch = false
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        WDPage(title: "Git", subtitle: subtitle) {
            HStack(spacing: 6) {
                if !windowed { OpenInWindowButton(title: "Open Git", identifier: "git-open-window") { WDGitWindow.show() } }
                WDIconButton(symbol: "folder.badge.plus", label: "Add Folder") { workspace.chooseFolder { Task { await model.reload() } } }
                WDIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await model.reload() } }
            }
        } content: {
            if model.repos.isEmpty {
                if !model.scanned { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if workspace.folders.isEmpty {
                    WDEmpty(symbol: "folder.badge.gearshape", title: "Choose your course folder",
                            message: "Pick the folder that holds your projects (for example ~/Developer/WDD330). Git looks inside it for repositories.",
                            action: ("Choose Folder…", { workspace.chooseFolder { Task { await model.reload() } } }))
                } else {
                    WDEmpty(symbol: "questionmark.folder", title: "No repositories found",
                            message: "Nothing under \(workspace.folders.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")) has a .git folder yet. Run git init in a project, or add another folder.",
                            action: ("Add Another Folder…", { workspace.chooseFolder { Task { await model.reload() } } }))
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    repoList.frame(width: 170)
                    detail
                }
            }
        }
        .task {
            await model.reload()
            await model.loadPR()
            // Keep the status fresh while the page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                if model.busy == nil { await model.refreshAll() }
            }
        }
        .onChange(of: tab) { _, t in
            Task {
                if t == .history { await model.loadHistory() }
                if t == .branches { await model.loadBranchInfos() }
                if t == .week { await model.loadWeek() }
            }
        }
    }

    private var subtitle: String {
        if let repo = model.selected, let snap = model.snapshot { return repo.name + " · " + (snap.branch ?? "") }
        return "\(model.repos.count) repositor\(model.repos.count == 1 ? "y" : "ies")"
    }

    // MARK: Repo list

    private var repoList: some View {
        ScrollView {
            VStack(spacing: 3) {
                Button { model.showDashboard = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 12, weight: .semibold))
                        Text("All Repos").font(.system(size: 12.5, weight: .semibold))
                        Spacer(minLength: 2)
                        let attention = model.repos.filter { model.snapshots[$0.id].map { $0.dirty || $0.ahead > 0 || $0.behind > 0 } == true }.count
                        if attention > 0 { WDBadge(text: "\(attention)", tint: WDStyle.warn) }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(model.showDashboard ? WDStyle.accent.opacity(0.2) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("git-all-repos")
                Divider().padding(.vertical, 2)
                ForEach(model.repos) { repo in
                    let snap = model.snapshots[repo.id]
                    Button { model.showDashboard = false; model.selectedID = repo.id } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(repo.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                                Text(snap?.branch ?? " ").font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if let snap {
                                if snap.dirty { WDBadge(text: "\(snap.changes.count)", tint: WDStyle.warn) }
                                else if snap.ahead > 0 { WDBadge(text: "↑\(snap.ahead)", tint: WDStyle.accent) }
                            }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(!model.showDashboard && model.selectedID == repo.id ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(repo.name)
                    .accessibilityAddTraits(model.selectedID == repo.id ? .isSelected : [])
                    .accessibilityIdentifier("git-repo-" + repo.name)
                }
            }
            .padding(2)
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if model.showDashboard {
            VStack(spacing: 8) {
                bannerView
                WDGitDashboard(model: model)
            }
        } else if let repo = model.selected, let snap = model.snapshot {
            VStack(spacing: 8) {
                branchBar(repo, snap)
                bannerView
                WDSegmented(options: [(WDGitTab.changes, "Changes"), (.history, "History"), (.branches, "Branches"), (.stash, "Stash"), (.merge, snap.changes.contains(where: \.conflicted) ? "Merge ⚠︎" : "Merge"), (.week, "Week")], selection: $tab, identifier: "git-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch tab {
                case .changes: changes(repo, snap)
                case .history: WDGitHistoryView(model: model)
                case .branches: WDGitBranchesView(model: model)
                case .stash: WDStashView(model: model)
                case .merge: WDMergeView(model: model)
                case .week: week
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var bannerView: some View {
        if let banner = model.banner {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: banner.error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(banner.error ? WDStyle.danger : WDStyle.good)
                        Text(banner.text).font(.system(size: 11.5)).lineLimit(3).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { model.banner = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(WDStyle.secondary).accessibilityLabel("Dismiss message")
                    }
                    .padding(8)
                    .background((banner.error ? WDStyle.danger : WDStyle.good).opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityIdentifier("git-banner")
                }
    }

    private func branchBar(_ repo: WDRepo, _ snap: WDGitSnapshot) -> some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(model.branches, id: \.self) { b in
                    Button(b) { Task { await model.checkout(b) } }
                }
                Divider()
                Button("New Branch…") { creatingBranch = true }
            } label: {
                Label(snap.branch ?? "—", systemImage: "arrow.triangle.branch").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
            .accessibilityIdentifier("git-branch-menu")
            if snap.ahead > 0 { WDBadge(text: "↑ \(snap.ahead) to push", tint: WDStyle.accent) }
            if snap.behind > 0 { WDBadge(text: "↓ \(snap.behind) behind", tint: WDStyle.warn) }
            if snap.upstream == nil && snap.remoteURL != nil && snap.hasCommits { WDBadge(text: "not pushed", tint: WDStyle.warn) }
            if snap.remoteURL == nil { WDBadge(text: "no remote", tint: .secondary) }
            Spacer(minLength: 4)
            if let busy = model.busy { ProgressView().controlSize(.small); Text(busy).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
            WDIconButton(symbol: "arrow.down.circle", label: "Pull") { Task { await model.pull() } }
            WDIconButton(symbol: "arrow.up.circle", label: "Push") { Task { await model.push() } }
            WDButton(title: model.prState ?? "Pull Request", symbol: "arrow.triangle.pull", id: "git-pr") { Task { await model.openPullRequest() } }
                .disabled(snap.remoteURL == nil)
            WDIconButton(symbol: "arrow.up.forward.square", label: "Open on GitHub") { model.openRepoOnGitHub() }
                .disabled(WDGit.githubSlug(snap.remoteURL) == nil)
            WDIconButton(symbol: "folder", label: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([repo.url]) }
        }
        .disabled(model.busy != nil)
        .popover(isPresented: $creatingBranch) {
            VStack(alignment: .leading, spacing: 8) {
                Text("New branch").font(.headline)
                WDField(prompt: "feature/cart-total", text: $newBranch, mono: true, identifier: "git-new-branch")
                    .frame(width: 220).onSubmit(makeBranch)
                HStack { Spacer(); WDButton(title: "Create", prominent: true, action: makeBranch) }
            }
            .padding(14)
        }
    }

    private func makeBranch() {
        let name = newBranch
        newBranch = ""
        creatingBranch = false
        Task { await model.createBranch(name) }
    }

    // MARK: Changes

    private func changes(_ repo: WDRepo, _ snap: WDGitSnapshot) -> some View {
        VStack(spacing: 8) {
            if snap.changes.isEmpty {
                WDEmpty(symbol: "checkmark.seal", title: "Working tree clean",
                        message: snap.ahead > 0 ? "Everything is committed. \(snap.ahead) commit\(snap.ahead == 1 ? "" : "s") waiting to be pushed." : "Nothing to commit.")
            } else {
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 4) {
                        HStack {
                            WDLabel("\(snap.changes.count) changed · \(snap.stagedCount) staged")
                            Spacer()
                            Button(snap.stagedCount == snap.changes.count ? "Unstage all" : "Stage all") {
                                Task { snap.stagedCount == snap.changes.count ? await model.unstageAll() : await model.stageAll() }
                            }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(WDStyle.accent)
                            .accessibilityIdentifier("git-stage-all")
                        }
                        ScrollView {
                            VStack(spacing: 1) {
                                ForEach(snap.changes) { change in fileRow(change) }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                    .frame(width: 190)
                    diffView
                }
                .frame(maxHeight: .infinity)
                commitBar(snap)
            }
        }
    }

    private func fileRow(_ change: WDGitChange) -> some View {
        let selected = model.selectedFile == change.path
        let tint: Color = change.conflicted ? WDStyle.danger : (change.letter == "D" ? WDStyle.danger : (change.letter == "M" ? WDStyle.warn : WDStyle.good))
        return HStack(spacing: 6) {
            Button { Task { await model.toggleStage(change) } } label: {
                Image(systemName: change.staged ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13)).foregroundStyle(change.staged ? WDStyle.accent : WDStyle.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(change.staged ? "Unstage \(change.path)" : "Stage \(change.path)")
            .accessibilityIdentifier("git-stage-" + change.path)
            Text(change.letter).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(tint).frame(width: 12)
            Text(change.path).font(.system(size: 11.5)).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            Button { discard(change) } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 10)) }
                .buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).help("Discard changes")
                .accessibilityLabel("Discard \(change.path)").accessibilityIdentifier("git-discard-" + change.path)
            if change.untracked || WDGit.risky(change.path) != nil {
                Button { Task { await model.ignore(change.path) } } label: { Image(systemName: "eye.slash").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).help("Add to .gitignore").accessibilityLabel("Ignore \(change.path)").accessibilityIdentifier("git-ignore-" + change.path)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? WDStyle.accent.opacity(0.2) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedFile = change.path }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("git-file-" + change.path)
    }

    private func discard(_ change: WDGitChange) {
        let isNew = change.untracked || change.index == "A"
        wdConfirm(navigation, windowed: windowed,
                  title: "Discard changes to \((change.path as NSString).lastPathComponent)?",
                  message: isNew ? "The new file moves to the Trash, so you can still get it back."
                                 : "The file goes back to its last committed version. This can't be undone.",
                  confirmTitle: isNew ? "Move to Trash" : "Discard") {
            Task { await model.discard(change) }
        }
    }

    private var diffView: some View {
        Group {
            if let note = model.diffNote {
                Text(note).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.diff.isEmpty {
                Text("Select a file to see what changed.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.diff) { line in
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(line.kind))
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(background(line.kind))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if model.diffTruncated {
                            Text("… diff cut for speed. Open the file to see the rest.").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).padding(8)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("git-diff")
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

    private func commitBar(_ snap: WDGitSnapshot) -> some View {
        @Bindable var model = model
        return HStack(spacing: 6) {
            WDField(prompt: "Commit message", text: $model.commitMessage, identifier: "git-message")
                .onSubmit { Task { await self.model.commit(push: false) } }
            Menu {
                ForEach(self.model.messageSuggestions(), id: \.self) { m in Button(m) { self.model.commitMessage = m } }
            } label: { Image(systemName: "wand.and.stars").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26) }
            .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize().help("Suggest a commit message").accessibilityLabel("Suggest Message").accessibilityIdentifier("git-suggest")
            WDButton(title: "Commit", id: "git-commit") { Task { await self.model.commit(push: false) } }
            WDButton(title: "Commit & Push", symbol: "arrow.up", prominent: true, id: "git-commit-push") { Task { await self.model.commit(push: true) } }
                .keyboardShortcut(.return, modifiers: .command)
        }
        .disabled(model.busy != nil)
    }

    // MARK: Weekly summary

    private var week: some View {
        @Bindable var model = model
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDSegmented(options: [(7, "7 days"), (14, "14 days"), (30, "30 days")], selection: $model.weekDays, identifier: "git-week-range")
                WDSegmented(options: [(true, "Just mine"), (false, "Everyone")], selection: $model.weekMineOnly, identifier: "git-week-who")
                Spacer()
                WDButton(title: "Copy as Markdown", symbol: "doc.on.doc", id: "git-week-copy") { wdCopy(self.model.weekMarkdown(), navigation, message: "Summary copied") }
            }
            if model.weekLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.week.isEmpty {
                WDEmpty(symbol: "calendar", title: "No commits in this period", message: "Nothing was committed in your repos over the last \(model.weekDays) days.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        let total = model.week.reduce(0) { $0 + $1.commits.count }
                        let added = model.week.reduce(0) { $0 + $1.added }
                        let removed = model.week.reduce(0) { $0 + $1.removed }
                        Text("\(total) commit\(total == 1 ? "" : "s") · \(model.week.count) repo\(model.week.count == 1 ? "" : "s") · +\(added) −\(removed)")
                            .font(.system(size: 13, weight: .semibold))
                        ForEach(model.week) { entry in
                            WDCard {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(entry.repo.name).font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Text("\(wdPlural(entry.commits.count, "commit")) · \(wdPlural(entry.files, "file")) · +\(entry.added) −\(entry.removed)")
                                            .font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                                    }
                                    ForEach(entry.commits) { c in
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            Text(c.date.suffix(5)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                                            Text(c.subject).font(.system(size: 12)).lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text("+\(c.added) −\(c.removed)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity)
        .task { await model.loadWeek() }
        .onChange(of: model.weekDays) { Task { await self.model.loadWeek() } }
        .onChange(of: model.weekMineOnly) { Task { await self.model.loadWeek() } }
    }
}

/// The Git tool in a window of its own: every repo, the commit graph, branches and the diff with room to work.
@MainActor
enum WDGitWindow {
    private static let window = ToolWindow(
        title: "Git", size: NSSize(width: 1180, height: 760), minSize: NSSize(width: 760, height: 460),
        autosaveName: "FluenceGitWindow"
    ) { close in AnyView(WDGitScreen(dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}
