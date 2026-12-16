import AppKit
import FluenceFiles
import Observation
import SwiftUI

/// One "Group Similar Files" or "Find Duplicates" run and its proposals.
@MainActor
@Observable
final class FRFinderRun {
    enum Kind { case groups, duplicates }
    static let shared = FRFinderRun()
    private(set) var folderID: UUID?
    private(set) var kind = Kind.groups
    private(set) var running = false
    private(set) var status = ""
    var proposals: [FRProposal] = []
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ kind: Kind, folder: FRFolder, config: FRConfig) {
        task?.cancel()
        self.kind = kind; folderID = folder.id; running = true; proposals = []; message = nil; status = "Looking at the files…"
        let id = folder.id
        task = Task {
            await FREngine.shared.use(config)
            let files = await FREngine.shared.files(in: id, topLevelOnly: kind == .groups, limit: kind == .groups ? 300 : 3000)
            let progress: @Sendable (Int, Int) async -> Void = { done, total in
                await MainActor.run { FRFinderRun.shared.status = "Looking at picture or file \(done) of \(total)…" }
            }
            let found = kind == .groups ? await FRFinder.similarGroups(files, progress: progress) : await FRFinder.duplicates(files, progress: progress)
            guard !Task.isCancelled else { return }
            proposals = found
            running = false
            if found.isEmpty { message = kind == .groups ? "No three files here are alike enough to group." : "No duplicate files found." }
        }
    }

    /// For the off-screen snapshot test only.
    func preview(_ folder: UUID, _ items: [FRProposal]) { folderID = folder; proposals = items; running = false }

    func close() { task?.cancel(); folderID = nil; proposals = []; running = false; message = nil }

    /// Where an accepted proposal's files go.
    func destination(_ proposal: FRProposal, folder: FRFolder) -> String {
        let name = kind == .duplicates ? "Duplicates" : (FRNames.safeComponent(proposal.title) ?? "Similar files")
        return (folder.path as NSString).appendingPathComponent(name)
    }

    func accept(folder: FRFolder, config: FRConfig) {
        let chosen = proposals.filter(\.include)
        let files = chosen.flatMap { p in p.files.map { (path: $0, destination: destination(p, folder: folder)) } }
        guard !files.isEmpty else { return }
        let label = kind == .duplicates ? "Gathered duplicates" : "Grouped similar files"
        let count = files.count
        close()
        folderID = folder.id
        Task {
            await FREngine.shared.use(config)
            let batch = await FREngine.shared.move(files, folderID: folder.id, label: label)
            let moved = batch?.activeItems.count ?? 0
            message = "Moved \(moved) of \(count) files. Undo it from History."
        }
    }
}

struct FRFinderCard: View {
    let store: FRStore
    let folder: FRFolder
    @State private var run = FRFinderRun.shared

    var body: some View {
        WDCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tidy what's here").font(.system(size: 13, weight: .semibold))
                        Text("Group similar files into new folders, or gather extra copies into a Duplicates folder. You see everything first, and nothing is deleted.")
                            .font(.caption).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    WDButton(title: "Group Similar Files", symbol: "square.grid.2x2", id: "fr-group") { run.start(.groups, folder: folder, config: store.config) }
                        .disabled(run.running)
                    WDButton(title: "Find Duplicates", symbol: "doc.on.doc", id: "fr-duplicates") { run.start(.duplicates, folder: folder, config: store.config) }
                        .disabled(run.running)
                }
                if run.folderID == folder.id {
                    if run.running {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(run.status).font(.caption).foregroundStyle(WDStyle.secondary)
                            Spacer()
                            WDButton(title: "Stop", id: "fr-finder-stop") { run.close() }
                        }
                    }
                    if let message = run.message { Text(message).font(.caption).foregroundStyle(WDStyle.secondary).accessibilityIdentifier("fr-finder-message") }
                    if !run.proposals.isEmpty { proposals }
                }
            }
        }
    }

    private var proposals: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().opacity(0.4)
            ForEach($run.proposals) { $proposal in
                HStack(alignment: .top, spacing: 8) {
                    Toggle("", isOn: $proposal.include).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Include " + proposal.title)
                    VStack(alignment: .leading, spacing: 3) {
                        if run.kind == .groups {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.plus").foregroundStyle(WDStyle.accent)
                                TextField("Folder name", text: $proposal.title).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                                Text(wdPlural(proposal.files.count, "file")).font(.caption).foregroundStyle(WDStyle.secondary)
                            }
                        } else {
                            Text(proposal.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        }
                        Text(proposal.files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(3)
                    }
                    Spacer()
                    WDIconButton(symbol: "magnifyingglass", label: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting((proposal.files + [proposal.keeping].compactMap { $0 }).map { URL(fileURLWithPath: $0) })
                    }
                }
            }
            HStack {
                Spacer()
                WDButton(title: "Cancel", id: "fr-finder-cancel") { run.close() }
                WDButton(title: run.kind == .groups ? "Make Folders and Move" : "Move Copies to Duplicates", symbol: "checkmark", prominent: true, id: "fr-finder-accept") {
                    run.accept(folder: folder, config: store.config)
                }
                .disabled(!run.proposals.contains(where: \.include))
            }
        }
    }
}

/// "Describe a rule": a sentence becomes a draft that opens in the editor.
struct FRDescribeRuleCard: View {
    let folder: FRFolder
    let open: (FRRule) -> Void
    @State private var words = ""
    @State private var thinking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(WDStyle.accent)
                TextField("Describe a rule, like “put PDF receipts into Receipts and rename them”", text: $words)
                    .textFieldStyle(.roundedBorder).onSubmit(make).accessibilityIdentifier("fr-describe-rule")
                if thinking { ProgressView().controlSize(.small) }
                WDButton(title: "Draft Rule", id: "fr-draft-rule", action: make).disabled(thinking || words.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(WDStyle.warn) }
        }
    }

    private func make() {
        let text = words.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !thinking else { return }
        thinking = true; problem = nil
        Task {
            let rule = await FRFinder.draftRule(text, folder: folder)
            thinking = false
            if let rule { words = ""; open(rule) }
            else { problem = FRAI.appleAvailable ? "I couldn't turn that into a rule. Say what files and what to do with them." : "This needs Apple's on-device model, which isn't available." }
        }
    }
}

/// Sends files to a folder's rules from anywhere: the notch, the Shelf, or a drop on the window.
@MainActor
enum FRSendToRules {
    static func send(_ urls: [URL], to folder: FRFolder) {
        FRStore.shared.start()
        Task {
            await FREngine.shared.sortDropped(urls.map(\.path), folderID: folder.id)
        }
        NotchActivityCenter.shared.flash(symbol: "folder.badge.gearshape", text: "Sorting \(urls.count)", tint: .teal)
    }

    /// A small menu at the pointer: which folder's rules?
    static func choose(_ urls: [URL]) {
        FRStore.shared.loadIfNeeded()
        let folders = FRStore.shared.config.folders.filter { !$0.rules.isEmpty }
        let menu = NSMenu()
        if folders.isEmpty {
            menu.addItem(withTitle: "Set up a folder in Folder Rules first", action: nil, keyEquivalent: "")
        } else {
            let header = NSMenuItem(title: "Sort \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files") with the rules of…", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for folder in folders {
                let handler = MenuHandler { send(urls, to: folder) }
                let item = NSMenuItem(title: folder.name, action: #selector(MenuHandler.fire), keyEquivalent: "")
                item.target = handler
                // The menu item holds its target weakly; this keeps it alive as long as the item.
                item.representedObject = handler
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

@MainActor
private final class MenuHandler: NSObject {
    private let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    @objc func fire() { run() }
}
