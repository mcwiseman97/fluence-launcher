import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// One click to get into a frame of mind: a scene opens a set of apps, web pages, files and folders together, and
/// can keep the Mac awake while you work. Build one from scratch, or save whatever is open right now.
extension BuiltInDockWidgets {
    static let scenes = DockWidget(
        id: "scenes", title: "Scenes", symbol: "square.stack.3d.up",
        tile: { AnyView(ScenesTile()) },
        detail: { AnyView(ScenesPopup()) },
        detailSize: CGSize(width: 420, height: 540),
        inline: { AnyView(ScenesInline()) },
        inlineWidth: 180
    )
}

struct SceneItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case app, link, file }
    var id = UUID()
    var kind: Kind
    /// A path for apps and files, a web address for links.
    var value: String

    var title: String {
        switch kind {
        case .link: URL(string: value)?.host ?? value
        case .app, .file: URL(fileURLWithPath: value).deletingPathExtension().lastPathComponent
        }
    }
}

struct DockScene: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var symbol = "square.stack.3d.up"
    var items: [SceneItem] = []
    var keepAwake = false
}

@MainActor
@Observable
final class ScenesModel {
    static let shared = ScenesModel()
    static let symbols = ["square.stack.3d.up", "graduationcap", "laptopcomputer", "pencil.and.ruler", "paintbrush",
                          "briefcase", "gamecontroller", "music.note", "book", "moon", "bolt", "flame"]

    private(set) var scenes: [DockScene] = []
    private(set) var message: String?

    private init() {
        scenes = DockWidgetStore.load([DockScene].self, widget: "scenes", file: "scenes.json") ?? []
    }

    func scene(_ id: UUID) -> DockScene? { scenes.first { $0.id == id } }

    @discardableResult
    func create(name: String = "New Scene", items: [SceneItem] = []) -> UUID {
        let scene = DockScene(name: name, items: items)
        scenes.append(scene)
        save()
        return scene.id
    }

    func update(_ scene: DockScene) {
        guard let index = scenes.firstIndex(where: { $0.id == scene.id }) else { return }
        scenes[index] = scene
        save()
    }

    func delete(_ id: UUID) {
        scenes.removeAll { $0.id == id }
        save()
    }

    private func save() { DockWidgetStore.save(scenes, widget: "scenes", file: "scenes.json") }

    /// Apps that are open and visible in the Dock right now, other than this one.
    static func openApps() -> [SceneItem] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { $0.bundleURL?.path }
            .sorted()
            .map { SceneItem(kind: .app, value: $0) }
    }

    /// Only web links are opened by a scene, so one can't be made to launch some other kind of handler.
    static func normalizedLink(_ text: String) -> String? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
        return url.absoluteString
    }

    func launch(_ scene: DockScene) {
        var opened = 0
        for item in scene.items {
            switch item.kind {
            case .app:
                let url = URL(fileURLWithPath: item.value)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                opened += 1
            case .link:
                if let link = Self.normalizedLink(item.value), let url = URL(string: link) {
                    NSWorkspace.shared.open(url)
                    opened += 1
                }
            case .file:
                guard FileManager.default.fileExists(atPath: item.value) else { continue }
                NSWorkspace.shared.open(URL(fileURLWithPath: item.value))
                opened += 1
            }
        }
        if scene.keepAwake { CaffeineService.shared.start(for: nil) }
        message = opened == 0 ? "Nothing in \(scene.name) could be opened." : "Opened \(scene.name)."
    }

    func clearMessage() { message = nil }
}

private struct ScenesInline: View {
    @State private var model = ScenesModel.shared
    var body: some View {
        DockInlineLabel(symbol: "square.stack.3d.up", title: "Scenes",
                        detail: model.scenes.isEmpty ? "Set one up" : "\(model.scenes.count) ready to open")
    }
}

private struct ScenesTile: View {
    @State private var model = ScenesModel.shared
    var body: some View {
        DockTileLabel(symbol: "square.stack.3d.up",
                      value: model.scenes.isEmpty ? "Scenes" : "\(model.scenes.count)",
                      caption: model.scenes.isEmpty ? "set up" : (model.scenes.count == 1 ? "scene" : "scenes"),
                      iconSize: 16)
    }
}

private struct ScenesPopup: View {
    @State private var model = ScenesModel.shared
    @State private var editing: UUID?

    var body: some View {
        Group {
            if let editing, model.scene(editing) != nil {
                SceneEditor(id: editing, done: { self.editing = nil })
            } else {
                list
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Scenes", systemImage: "square.stack.3d.up").font(.headline)
                Spacer()
                Button { editing = model.create() } label: { Label("New", systemImage: "plus") }
                    .controlSize(.small)
                    .accessibilityIdentifier("scenes-new")
            }
            if model.scenes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("Open everything for a task in one click.").font(.subheadline.weight(.medium))
                    Text("Make a scene for studying, writing, or a project: its apps, pages and folders open together.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Save what's open as a scene") {
                        editing = model.create(name: "Open now", items: ScenesModel.openApps())
                    }
                    .accessibilityIdentifier("scenes-capture")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.scenes) { scene in row(scene) }
                    }
                }
                .scrollIndicators(.hidden)
                Button { editing = model.create(name: "Open now", items: ScenesModel.openApps()) } label: {
                    Label("Save what's open as a scene", systemImage: "camera.viewfinder")
                }
                .controlSize(.small)
                .accessibilityIdentifier("scenes-capture")
            }
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ scene: DockScene) -> some View {
        HStack(spacing: 12) {
            Image(systemName: scene.symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(summary(scene)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { editing = scene.id } label: { Image(systemName: "pencil").frame(width: 26, height: 26).contentShape(.rect) }
                .buttonStyle(DockRowButtonStyle())
                .help("Edit \(scene.name)")
                .accessibilityLabel("Edit \(scene.name)")
                .accessibilityIdentifier("scene-edit-" + scene.id.uuidString)
            Button { model.launch(scene) } label: {
                Label("Open", systemImage: "play.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("scene-open-" + scene.id.uuidString)
        }
        .padding(8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scene-row-" + scene.id.uuidString)
    }

    private func summary(_ scene: DockScene) -> String {
        let apps = scene.items.filter { $0.kind == .app }.count
        let links = scene.items.filter { $0.kind == .link }.count
        let files = scene.items.filter { $0.kind == .file }.count
        var parts: [String] = []
        if apps > 0 { parts.append("\(apps) app\(apps == 1 ? "" : "s")") }
        if links > 0 { parts.append("\(links) page\(links == 1 ? "" : "s")") }
        if files > 0 { parts.append("\(files) file\(files == 1 ? "" : "s")") }
        if scene.keepAwake { parts.append("stays awake") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: " · ")
    }
}

private struct SceneEditor: View {
    let id: UUID
    let done: () -> Void

    @State private var model = ScenesModel.shared
    @State private var draft: DockScene = DockScene(name: "")
    @State private var loaded = false
    @State private var link = ""
    @State private var linkError = false
    @State private var confirmingDelete = false
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { commit(); done() } label: { Label("Scenes", systemImage: "chevron.left") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("scene-back")
                Spacer()
                if confirmingDelete {
                    Button("Delete scene") { model.delete(id); done() }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                    Button("Cancel") { confirmingDelete = false }.controlSize(.small)
                } else {
                    Button { confirmingDelete = true } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).help("Delete this scene")
                        .accessibilityLabel("Delete scene")
                        .accessibilityIdentifier("scene-delete")
                }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(ScenesModel.symbols, id: \.self) { symbol in
                        Button { draft.symbol = symbol; commit() } label: { Image(systemName: symbol) }
                    }
                } label: {
                    Image(systemName: draft.symbol).font(.system(size: 16, weight: .medium)).frame(width: 36, height: 36)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Scene icon")
                TextField("Scene name", text: $draft.name)
                    .textFieldStyle(.plain)
                    .font(.title3.weight(.semibold))
                    .onSubmit(commit)
                    .accessibilityIdentifier("scene-name")
            }

            Toggle("Keep the Mac awake while it's open", isOn: $draft.keepAwake)
                .onChange(of: draft.keepAwake) { _, _ in commit() }
                .accessibilityIdentifier("scene-keep-awake")

            Text("ITEMS").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 4) {
                    if draft.items.isEmpty {
                        Text("Drop apps, files or folders here, add a page below, or pick an open app.")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 18)
                    }
                    ForEach(draft.items) { item in itemRow(item) }
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                        guard let data = data as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                        Task { @MainActor in add(url: url) }
                    }
                }
                return true
            }

            HStack(spacing: 8) {
                TextField("Add a web page", text: $link)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onSubmit(addLink)
                    .accessibilityIdentifier("scene-link")
                Button("Add", action: addLink).controlSize(.small).disabled(link.isEmpty)
                    .accessibilityIdentifier("scene-link-add")
                Menu("Open apps") {
                    let current = ScenesModel.openApps().filter { app in !draft.items.contains { $0.value == app.value } }
                    if current.isEmpty { Text("Nothing else is open") }
                    ForEach(current) { app in Button(app.title) { draft.items.append(app); commit() } }
                    if current.count > 1 {
                        Divider()
                        Button("Add all") { draft.items.append(contentsOf: current); commit() }
                    }
                }
                .controlSize(.small).fixedSize()
                .accessibilityIdentifier("scene-open-apps")
            }
            if linkError {
                Text("Use a web address that starts with http or https.").font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear {
            guard !loaded, let scene = model.scene(id) else { return }
            draft = scene
            loaded = true
        }
        .onDisappear { commit() }
    }

    private func itemRow(_ item: SceneItem) -> some View {
        HStack(spacing: 10) {
            Group {
                switch item.kind {
                case .app, .file: Image(nsImage: NSWorkspace.shared.icon(forFile: item.value)).resizable()
                case .link: Image(systemName: "safari").resizable().scaledToFit().padding(3)
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).lineLimit(1)
                Text(item.kind == .link ? item.value : item.kind.rawValue.capitalized)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                draft.items.removeAll { $0.id == item.id }
                commit()
            } label: { Image(systemName: "minus.circle").frame(width: 24, height: 24).contentShape(.rect) }
                .buttonStyle(DockRowButtonStyle())
                .accessibilityLabel("Remove \(item.title)")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func add(url: URL) {
        let path = url.standardizedFileURL.path
        guard !draft.items.contains(where: { $0.value == path }) else { return }
        draft.items.append(SceneItem(kind: url.pathExtension.lowercased() == "app" ? .app : .file, value: path))
        commit()
    }

    private func addLink() {
        guard let normalized = ScenesModel.normalizedLink(link) else { linkError = !link.isEmpty; return }
        linkError = false
        draft.items.append(SceneItem(kind: .link, value: normalized))
        link = ""
        commit()
    }

    private func commit() {
        guard loaded else { return }
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { draft.name = "Scene" }
        model.update(draft)
    }
}
