import AppKit
import FluenceFiles
import SwiftUI

/// Where the window is: a folder, the files waiting for a look, or history.
enum FRPage: Hashable {
    case review, history, folder(UUID)
}

struct FolderRulesView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var store = FRStore.shared
    @State private var page: FRPage = .review
    @State private var addError: String?
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        VStack(spacing: 10) {
            header
            if let notice = store.notice { banner(notice, symbol: "pause.circle", action: ("Resume All", { for f in store.config.folders { store.resume(f.id) } })) }
            if let error = addError { banner(error, symbol: "exclamationmark.triangle", action: ("OK", { addError = nil })) }
            if embedded { FRGlance(store: store, addFolder: addFolder) } else { windowBody }
        }
        .wdRoot()
        .onAppear {
            store.loadIfNeeded()
            store.loadHistoryIfNeeded()
            if case .review = page, store.pending.isEmpty, let first = store.config.folders.first { page = .folder(first.id) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Folder Rules").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("fr-subtitle")
            }
            Spacer(minLength: 6)
            if embedded { OpenInWindowButton(title: "Open Folder Rules", identifier: "fr-open-window") { FolderRulesWindow.show() } }
            WDIconButton(symbol: store.pausedAll ? "play.fill" : "pause.fill", label: store.pausedAll ? "Resume Folder Rules" : "Pause Folder Rules",
                         tint: store.pausedAll ? WDStyle.warn : nil) { store.pausedAll.toggle() }
            FRAddFolderMenu(addFolder: addFolder)
        }
    }

    private var subtitle: String {
        if store.config.folders.isEmpty { return "No folders yet" }
        var parts = [wdPlural(store.config.folders.count, "folder")]
        let today = store.todayCount.values.reduce(0, +)
        if today > 0 { parts.append("\(today) sorted today") }
        if !store.pending.isEmpty { parts.append("\(store.pending.count) waiting") }
        if store.working > 0 { parts.append("working on \(store.working)") }
        if store.pausedAll { parts.append("paused") }
        return parts.joined(separator: " · ")
    }

    private func banner(_ text: String, symbol: String, action: (String, () -> Void)) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(WDStyle.warn)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            WDButton(title: action.0, action: action.1)
        }
        .padding(10)
        .background(WDStyle.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func addFolder(_ preset: FRPreset) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch Folder"
        panel.message = "Choose a folder for “\(preset.title)”. It starts in Preview: nothing changes until you approve."
        if FileManager.default.fileExists(atPath: FRPaths.iCloudDrive), preset == .everything {
            panel.directoryURL = URL(fileURLWithPath: FRPaths.iCloudDrive)
        } else if preset == .tidyDownloads {
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let error = store.addFolder(url.path, preset: preset) {
            addError = error
        } else if let folder = store.config.folders.last {
            addError = nil
            page = .folder(folder.id)
            if embedded { FolderRulesWindow.show() }
        }
    }

    // MARK: Window

    private var windowBody: some View {
        HStack(alignment: .top, spacing: 14) {
            sidebar.frame(width: 220)
            Divider().opacity(0.5)
            Group {
                switch page {
                case .review: FRReviewPage(store: store)
                case .history: FRHistoryPage(store: store)
                case .folder(let id):
                    if store.folder(id) != nil { FRFolderPage(store: store, folderID: id, onRemoved: { page = .review }) }
                    else { FRReviewPage(store: store) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                sidebarRow(.review, "Review", "checklist", count: store.pending.count)
                sidebarRow(.history, "History", "clock.arrow.circlepath", count: store.interrupted.count)
                WDLabel("Folders").padding(.top, 12).padding(.leading, 8).padding(.bottom, 2)
                ForEach(store.config.folders) { folder in
                    sidebarRow(.folder(folder.id), folder.name, folder.isICloud ? "icloud" : "folder",
                               count: store.pending(in: folder.id).count, dimmed: !folder.enabled)
                }
                if store.config.folders.isEmpty {
                    Text("Add a folder to give it rules.").font(.caption).foregroundStyle(WDStyle.secondary).padding(.horizontal, 8)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func sidebarRow(_ target: FRPage, _ title: String, _ symbol: String, count: Int, dimmed: Bool = false) -> some View {
        let selected = page == target
        return Button { page = target } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(selected ? Color.white : WDStyle.accent)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(selected ? Color.white.opacity(0.25) : WDStyle.accent.opacity(0.15)))
                }
            }
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .opacity(dimmed && !selected ? 0.55 : 1)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? WDStyle.accent : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fr-nav-" + title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

/// "Add Folder" with the starting presets.
struct FRAddFolderMenu: View {
    let addFolder: (FRPreset) -> Void
    var body: some View {
        Menu {
            ForEach(FRPreset.allCases) { preset in
                Button { addFolder(preset) } label: { Label(preset.title, systemImage: preset.symbol) }
            }
        } label: {
            HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)); Text("Add Folder").font(.system(size: 12, weight: .semibold)) }
                .padding(.horizontal, 4)
        }
        .menuStyle(.button).buttonStyle(WDChipStyle(prominent: true)).menuIndicator(.hidden).fixedSize()
        .accessibilityIdentifier("fr-add-folder")
    }
}

// MARK: - Launcher glance

struct FRGlance: View {
    let store: FRStore
    let addFolder: (FRPreset) -> Void

    var body: some View {
        if store.config.folders.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.gearshape").font(.system(size: 30, weight: .light)).foregroundStyle(WDStyle.tertiary)
                Text("Give a folder rules").font(.system(size: 15, weight: .semibold))
                Text("New files get plain-word names from what's in them, then are sorted and tagged. Folders start in Preview, nothing is ever deleted, and every change can be undone.")
                    .font(.system(size: 12)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                HStack {
                    ForEach([FRPreset.tidyDownloads, .namePictures, .everything]) { preset in
                        WDButton(title: preset.title, symbol: preset.symbol, id: "fr-preset-" + preset.rawValue) { addFolder(preset) }
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 36)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !store.pending.isEmpty { waiting }
                    folders
                    if let last = store.history.first(where: { !$0.activeItems.isEmpty || !$0.complete }) { lastBatch(last) }
                }
                .padding(.bottom, 44)
            }
            .scrollIndicators(.never)
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                WDLabel("Waiting for you")
                Spacer()
                let approvable = store.pending.filter { !$0.plan.isEmpty }
                if approvable.count > 1 {
                    WDButton(title: "Approve All \(approvable.count)", symbol: "checkmark", prominent: true, id: "fr-glance-approve-all") {
                        store.approve(Set(approvable.map(\.id)))
                    }
                }
            }
            ForEach(store.pending.prefix(4)) { item in FRPendingRow(item: item, store: store, compact: true) }
            if store.pending.count > 4 {
                Button("\(store.pending.count - 4) more in Review") { FolderRulesWindow.show() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(WDStyle.accent)
            }
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 6) {
            WDLabel("Folders")
            let today = store.todayCount
            ForEach(store.config.folders) { folder in
                Button { FolderRulesWindow.show() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: folder.isICloud ? "icloud" : "folder").font(.system(size: 15)).foregroundStyle(WDStyle.accent).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(folder.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text("\(wdPlural(folder.rules.filter(\.enabled).count, "rule")) · \(folder.depth == .topLevel ? "top level" : "with subfolders")")
                                .font(.caption).foregroundStyle(WDStyle.secondary)
                        }
                        Spacer()
                        if let n = today[folder.id], n > 0 { Text("\(n) today").font(.caption).foregroundStyle(WDStyle.secondary) }
                        WDBadge(text: folder.enabled ? folder.mode.title : "Off", tint: !folder.enabled ? .secondary : (folder.mode == .automatic ? WDStyle.good : WDStyle.warn))
                    }
                    .padding(10)
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fr-glance-folder-" + folder.name)
            }
        }
    }

    private func lastBatch(_ batch: FRBatch) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WDLabel("Last change")
            WDCard {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(batchTitle(batch)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(batch.date.formatted(.relative(presentation: .named)) + (batch.usedCloud ? " · used the cloud" : ""))
                            .font(.caption).foregroundStyle(WDStyle.secondary)
                    }
                    Spacer()
                    if !batch.undone, !batch.activeItems.isEmpty {
                        WDButton(title: "Undo", symbol: "arrow.uturn.backward", id: "fr-glance-undo") { store.undo(batch) }
                    } else if batch.undone {
                        WDBadge(text: "Undone")
                    }
                }
            }
        }
    }

    private func batchTitle(_ b: FRBatch) -> String {
        if !b.complete { return "Interrupted batch in \(b.folderName)" }
        let n = b.activeItems.count
        if n == 1, let item = b.activeItems.first { return "“\(item.finalName)” in \(b.folderName)" }
        return "\(n) files sorted in \(b.folderName)"
    }
}

// MARK: - Waiting files

struct FRPendingRow: View {
    let item: FRPending
    let store: FRStore
    var compact = false
    var selected: Binding<Bool>?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let selected {
                Toggle("", isOn: selected).toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
                    .accessibilityLabel("Select " + item.name)
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: FRFileOps.exists(item.path) ? item.path : (item.path as NSString).pathExtension))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    WDBadge(text: item.reasonTitle, tint: item.reason == .preview ? WDStyle.accent : WDStyle.warn)
                    if item.plan.usedCloud { Image(systemName: "icloud").font(.caption2).foregroundStyle(WDStyle.secondary).help("Used a cloud model") }
                }
                Text(item.plan.summary).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(compact ? 2 : 4).fixedSize(horizontal: false, vertical: true)
                if !compact || item.reason != .preview {
                    Text(item.note + (compact ? "" : " · \(item.folderName)")).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(compact ? 1 : 3)
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                if !item.plan.isEmpty {
                    WDButton(title: "Approve", symbol: "checkmark", prominent: true, id: "fr-approve-" + item.name) { store.approve([item.id]) }
                }
                WDButton(title: item.plan.isEmpty ? "Dismiss" : "Skip", id: "fr-skip-" + item.name) { store.skip([item.id]) }
            }
        }
        .padding(10)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
        }
    }
}

struct FRReviewPage: View {
    let store: FRStore
    @State private var selection: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review").font(.title3.weight(.semibold))
                    Text("Files a rule wants to change but that wait for you: Preview folders, answers the AI wasn't sure of, and big batches.")
                        .font(.caption).foregroundStyle(WDStyle.secondary)
                }
                Spacer()
                if !store.pending.isEmpty {
                    if !selection.isEmpty {
                        WDButton(title: "Skip \(selection.count)", id: "fr-review-skip-selected") { store.skip(selection); selection = [] }
                        WDButton(title: "Approve \(selection.count)", symbol: "checkmark", prominent: true, id: "fr-review-approve-selected") { store.approve(selection); selection = [] }
                    } else {
                        WDButton(title: "Approve All", symbol: "checkmark", prominent: true, id: "fr-review-approve-all") {
                            store.approve(Set(store.pending.filter { !$0.plan.isEmpty }.map(\.id)))
                        }
                    }
                }
            }
            if store.pending.isEmpty {
                WDEmpty(symbol: "checkmark.circle", title: "Nothing waiting", message: "When a folder is in Preview, or the AI isn't sure, files wait here with what the rule would do.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.pending) { item in
                            FRPendingRow(item: item, store: store, selected: Binding(
                                get: { selection.contains(item.id) },
                                set: { if $0 { selection.insert(item.id) } else { selection.remove(item.id) } }))
                        }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
    }
}

// MARK: - History

struct FRHistoryPage: View {
    let store: FRStore
    @State private var open: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("History").font(.title3.weight(.semibold))
                Text("Every change Folder Rules made, newest first. Undo puts files back with their old names; copies are kept, because Folder Rules never deletes files.")
                    .font(.caption).foregroundStyle(WDStyle.secondary)
            }
            if store.history.isEmpty {
                WDEmpty(symbol: "clock", title: "No changes yet", message: "Sorted files show up here with Undo.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.history) { batch in row(batch) }
                    }
                }
            }
        }
        .onAppear { store.reloadHistory() }
    }

    private func row(_ batch: FRBatch) -> some View {
        let isOpen = open.contains(batch.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.smooth(duration: 0.15)) { if isOpen { open.remove(batch.id) } else { open.insert(batch.id) } }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(width: 12)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(batch.folderName) · \(wdPlural(batch.items.count, "file"))").font(.system(size: 13, weight: .semibold))
                        Text(batch.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(WDStyle.secondary)
                    }
                    Spacer()
                    if !batch.complete { WDBadge(text: "Interrupted", tint: WDStyle.warn) }
                    if batch.usedCloud { WDBadge(text: "Cloud", tint: WDStyle.accent) }
                    if batch.undone { WDBadge(text: "Undone") }
                    else if !batch.activeItems.isEmpty {
                        WDButton(title: "Undo All", symbol: "arrow.uturn.backward", id: "fr-undo-batch") { store.undo(batch) }
                    }
                }
                .padding(10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(batch.items) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.error != nil ? "exclamationmark.triangle" : (item.undone ? "arrow.uturn.backward.circle" : "checkmark.circle"))
                                .foregroundStyle(item.error != nil ? WDStyle.warn : (item.undone ? WDStyle.secondary : WDStyle.good))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.originalName == item.finalName ? item.finalName : "\(item.originalName) → \(item.finalName)")
                                    .font(.system(size: 12, weight: .medium)).lineLimit(2).truncationMode(.middle)
                                Text(item.error ?? item.summary).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(2)
                                if let note = item.undoNote { Text(note).font(.caption).foregroundStyle(WDStyle.warn) }
                            }
                            Spacer()
                            if !item.undone, item.error == nil, item.ops.contains(where: \.done) {
                                WDButton(title: "Undo", id: "fr-undo-item-" + item.finalName) { store.undo(batch, items: [item.id]) }
                                WDIconButton(symbol: "magnifyingglass", label: "Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.finalPath)])
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}
