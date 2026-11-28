import AppKit
import FluenceFiles
import FluenceTools
import SwiftUI

extension LauncherTool {
    @MainActor static let folderRules = LauncherTool(
        id: "folder-rules", title: "Folder Rules",
        summary: "Name, sort and tag new files by what's in them, with undo for everything",
        symbol: "folder.badge.gearshape", tint: .teal,
        keywords: ["folder rules", "rules", "sort", "sort files", "organize", "organise", "tidy", "hazel", "auto rename", "rename photos",
                   "name screenshots", "watch folder", "downloads", "clean up downloads", "file sorting", "smart folder"],
        screen: { dismiss in AnyView(FolderRulesView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(FolderRulesOptions()) },
        jarvis: [.folderRulesStatus, .folderRulesPause, .folderRulesUndoLast]
    )
}

@MainActor
enum FolderRulesWindow {
    private static let window = ToolWindow(
        title: "Folder Rules", size: NSSize(width: 1080, height: 720), minSize: NSSize(width: 820, height: 520),
        autosaveName: "FluenceFolderRulesWindow"
    ) { close in AnyView(FolderRulesView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

/// Starting points for a new folder. Every preset begins in Preview.
enum FRPreset: String, CaseIterable, Identifiable {
    case tidyDownloads, namePictures, nameScreenshots, nameDocuments, everything, empty
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tidyDownloads: "Tidy Downloads"
        case .namePictures: "Name photos in plain words"
        case .nameScreenshots: "Name screenshots"
        case .nameDocuments: "Name PDFs and documents"
        case .everything: "Name everything, every subfolder"
        case .empty: "Start empty"
        }
    }

    var detail: String {
        switch self {
        case .tidyDownloads: "Names pictures and documents, then files them into Installers, Pictures, Documents and Archives inside the folder."
        case .namePictures: "“IMG_4821.HEIC” becomes “Golden retriever on the beach.HEIC”, with a searchable description."
        case .nameScreenshots: "Names each screenshot by what it shows, like “Xcode build failed with 3 errors”."
        case .nameDocuments: "Names PDFs and documents from their content, with the date when the document has one."
        case .everything: "Renames pictures, documents, recordings and videos where they sit, in this folder and all its subfolders. Good for iCloud folders."
        case .empty: "No rules yet: write your own."
        }
    }

    var symbol: String {
        switch self {
        case .tidyDownloads: "tray.and.arrow.down"
        case .namePictures: "photo"
        case .nameScreenshots: "camera.viewfinder"
        case .nameDocuments: "doc.text"
        case .everything: "square.stack.3d.down.right"
        case .empty: "plus"
        }
    }

    func rules(for root: String) -> [FRRule] {
        let docs: [FRKind] = [.pdf, .document, .spreadsheet, .presentation, .text]
        let pictureRule = FRRule(name: "Name pictures", match: FRConditionGroup(mode: .all, conditions: [.kind([.image])]),
                                 actions: [.rename("{ai.title}"), .comment("{ai.description}")])
        let screenshotRule = FRRule(name: "Name screenshots", match: FRConditionGroup(mode: .all, conditions: [.kind([.screenshot])]),
                                    actions: [.rename("{ai.title}"), .comment("{ai.description}")])
        let docRule = FRRule(name: "Name documents", match: FRConditionGroup(mode: .all, conditions: [.kind(docs)]),
                             actions: [.rename("{ai.title}, {ai.date}"), .comment("{ai.description}")])
        let mediaRule = FRRule(name: "Name recordings and videos", match: FRConditionGroup(mode: .all, conditions: [.kind([.audio, .video])]),
                               actions: [.rename("{ai.title}"), .comment("{ai.description}")])
        func inside(_ name: String) -> String { (root as NSString).appendingPathComponent(name) }
        switch self {
        case .tidyDownloads:
            return [
                FRRule(name: "Installers", match: FRConditionGroup(conditions: [.kind([.installer])]),
                       actions: [.move(folder: inside("Installers"), subfolder: "", nested: .keepInPlace)]),
                FRRule(name: "Screenshots", match: FRConditionGroup(conditions: [.kind([.screenshot])]),
                       actions: [.rename("{ai.title}"), .comment("{ai.description}"), .move(folder: inside("Screenshots"), subfolder: "", nested: .keepInPlace)]),
                FRRule(name: "Pictures", match: FRConditionGroup(conditions: [.kind([.image])]),
                       actions: [.rename("{ai.title}"), .comment("{ai.description}"), .move(folder: inside("Pictures"), subfolder: "", nested: .keepInPlace)]),
                FRRule(name: "Documents", match: FRConditionGroup(conditions: [.kind(docs)]),
                       actions: [.rename("{ai.title}, {ai.date}"), .comment("{ai.description}"), .move(folder: inside("Documents"), subfolder: "", nested: .keepInPlace)]),
                FRRule(name: "Archives", match: FRConditionGroup(conditions: [.kind([.archive])]),
                       actions: [.move(folder: inside("Archives"), subfolder: "", nested: .keepInPlace)]),
            ]
        case .namePictures: return [pictureRule, screenshotRule]
        case .nameScreenshots: return [screenshotRule]
        case .nameDocuments: return [docRule]
        case .everything: return [screenshotRule, pictureRule, docRule, mediaRule]
        case .empty: return []
        }
    }
}

/// Folder Rules' page in Settings.
struct FolderRulesOptions: View {
    @AppStorage(FRNotch.summariesKey) private var summaries = true
    @AppStorage("folderRulesPauseOnBattery") private var pauseOnBattery = true
    @AppStorage(FRAISettings.localVisionModelKey) private var visionModel = ""
    @AppStorage(FRAISettings.cloudDailyCapKey) private var cloudCap = 200
    @AppStorage(FRAISettings.cloudProviderKey) private var cloudProvider = ""
    @AppStorage(FRJournal.retentionKey) private var historyDays = 90
    @State private var ai = AISettings.shared
    @State private var model = FROllamaModel.shared
    @State private var neverSend: [String] = UserDefaults.standard.stringArray(forKey: FRAISettings.neverSendKey) ?? []

    var body: some View {
        Section {
            Toggle("Notch summary after each batch", isOn: $summaries).accessibilityIdentifier("fr-setting-summaries")
            Toggle("Pause on Low Power Mode, low battery or when the Mac runs hot", isOn: $pauseOnBattery).accessibilityIdentifier("fr-setting-pause")
            Picker("Keep history for", selection: $historyDays) {
                ForEach([30, 90, 180, 365], id: \.self) { Text("\($0) days").tag($0) }
            }
            .accessibilityIdentifier("fr-setting-history")
        } header: { Text("Behavior") } footer: {
            Text("Each batch of new files sends one notification to the notch, with how many were renamed and moved. Undo is in Folder Rules' History.")
        }

        Section {
            HStack {
                Text("Apple's on-device model")
                Spacer()
                Text(FRAI.appleAvailable ? "Ready" : "Not available").foregroundStyle(.secondary)
            }
            TextField("Local vision model (Ollama)", text: $visionModel, prompt: Text(FRAISettings.defaultVisionModel))
                .accessibilityIdentifier("fr-setting-vision-model")
            HStack(spacing: 8) {
                Button(model.isDownloading ? "Downloading…" : "Download \(FRAISettings.defaultVisionModel)") { model.confirmAndPull() }
                    .disabled(model.isDownloading)
                    .accessibilityIdentifier("fr-setting-pull-model")
                if let status = model.status { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
        } header: { Text("AI on this Mac") } footer: {
            Text("Names are written on this Mac first. Apple's model looks at the picture itself and names its main subject. You can use a local vision model served by Ollama instead; leave the field blank to use Apple's model.")
        }

        Section {
            Picker("Cloud model", selection: $cloudProvider) {
                Text("Automatic (Ask AI's default)").tag("")
                ForEach(ai.providers.filter { !$0.isLocal && ai.hasKey($0) }, id: \.id) { p in Text("\(p.name) · \(p.model)").tag(p.id) }
            }
            .accessibilityIdentifier("fr-setting-cloud-provider")
            Stepper("At most \(cloudCap) cloud requests a day", value: $cloudCap, in: 0...5000, step: 50)
                .accessibilityIdentifier("fr-setting-cloud-cap")
            VStack(alignment: .leading, spacing: 4) {
                Text("Never send files from these folders").font(.callout)
                ForEach(neverSend, id: \.self) { path in
                    HStack {
                        Text(FRPlan.shortFolder(path)).lineLimit(1)
                        Spacer()
                        Button("Remove") { neverSend.removeAll { $0 == path }; saveNeverSend() }.buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { neverSend += panel.urls.map(\.path).filter { !neverSend.contains($0) }; saveNeverSend() }
                }
                .accessibilityIdentifier("fr-setting-never-send-add")
            }
        } header: { Text("Cloud, when unsure") } footer: {
            Text("Only for folders set to use the cloud, only when the Mac's answer is below the rule's confidence, and only with a key saved in Ask AI. What is sent: a 1024-pixel picture with no location or camera data, or the first 1,500 characters of text, plus the file name. Files tagged Private and files in the folders above are never sent.")
        }

        Section("Safety") {
            Label("Folder Rules never removes or deletes a file. It renames, moves, copies, tags and comments, and every change is written down first so it can be undone, even after a crash.", systemImage: "lock.shield")
            Label("Nothing is replaced: a taken name becomes “Name 2”. Moving to another disk copies the file, checks the copy and leaves the original.", systemImage: "doc.on.doc")
            Label("Files are read in a separate, sandboxed helper, so a broken download can't crash Fluence. The AI can only pick from the folders you set and can't change a file's extension.", systemImage: "shield.lefthalf.filled")
            Label("Hidden files, files still downloading or syncing, app bundles and code projects are left alone.", systemImage: "eye.slash")
        }
    }

    private func saveNeverSend() { UserDefaults.standard.set(neverSend, forKey: FRAISettings.neverSendKey) }
}

/// Downloads the suggested local vision model through Ollama, after asking.
@MainActor
@Observable
final class FROllamaModel {
    static let shared = FROllamaModel()
    private(set) var isDownloading = false
    private(set) var status: String?

    func confirmAndPull() {
        let name = FRAISettings.defaultVisionModel
        let alert = NSAlert()
        alert.messageText = "Download \(name) with Ollama?"
        alert.informativeText = "Ollama will download the model (several gigabytes) to its own folder. Folder Rules then uses it to name photos on this Mac. Ollama must be running."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        pull(name)
    }

    private func pull(_ name: String) {
        let base = AISettings.shared.provider(id: "ollama")?.baseURL ?? "http://localhost:11434/v1"
        guard let url = FRAI.ollamaURL(base, "api/pull") else { return }
        isDownloading = true
        status = "Starting…"
        Task {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 3600
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                for try await line in bytes.lines {
                    guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                    if let error = obj["error"] as? String { status = "Ollama: " + error; break }
                    let s = obj["status"] as? String ?? ""
                    if let done = obj["completed"] as? Double, let total = obj["total"] as? Double, total > 0 {
                        status = "\(s.capitalizedFirst) \(Int(done / total * 100))%"
                    } else { status = s.capitalizedFirst }
                    if s == "success" {
                        UserDefaults.standard.set(name, forKey: FRAISettings.localVisionModelKey)
                        status = "Ready. Folder Rules now uses \(name) for photos."
                    }
                }
            } catch {
                status = "Couldn't reach Ollama. Open Ollama, then try again."
            }
            isDownloading = false
        }
    }
}

// MARK: - Jarvis

extension JarvisToolCommand {
    @MainActor static let folderRulesStatus = JarvisToolCommand(
        name: "folder_rules_status",
        description: "Say what Folder Rules has been doing: which folders it watches, how many files it sorted today, and how many are waiting for review.",
        arguments: "none",
        run: { _ in
            let store = FRStore.shared
            store.loadIfNeeded()
            store.loadHistoryIfNeeded()
            guard !store.config.folders.isEmpty else { return "Folder Rules isn't watching any folders yet." }
            let today = store.todayCount
            let folders = store.config.folders.map { f in "\(f.name) (\(f.enabled ? f.mode.title : "off"), \(today[f.id] ?? 0) today)" }
            return "Watching " + folders.joined(separator: ", ") + ". \(store.pending.count) waiting for review." + (store.pausedAll ? " Paused." : "")
        }
    )

    @MainActor static let folderRulesPause = JarvisToolCommand(
        name: "folder_rules_pause",
        description: "Pause or resume Folder Rules (automatic file renaming and sorting). Paused, new files are left alone until it resumes.",
        arguments: "paused (true to pause, false to resume)",
        run: { args in
            let pause = (args["paused"] ?? "true").lowercased() != "false"
            FRStore.shared.loadIfNeeded()
            FRStore.shared.pausedAll = pause
            return pause ? "Folder Rules is paused." : "Folder Rules is running again."
        }
    )

    @MainActor static let folderRulesUndoLast = JarvisToolCommand(
        name: "folder_rules_undo_last",
        description: "Undo the most recent batch of renames and moves Folder Rules made, putting those files back where they were with their old names.",
        arguments: "none",
        risk: { _ in .confirm("Put the last batch of sorted files back as they were") },
        describe: { _ in "Undo Folder Rules' last batch" },
        run: { _ in
            let store = FRStore.shared
            store.loadIfNeeded()
            store.loadHistoryIfNeeded()
            guard let last = store.history.first(where: { !$0.undone && !$0.activeItems.isEmpty }) else { return "There's nothing to undo." }
            store.undo(last)
            return "Putting back \(last.activeItems.count) file\(last.activeItems.count == 1 ? "" : "s") in \(last.folderName)."
        }
    )
}
