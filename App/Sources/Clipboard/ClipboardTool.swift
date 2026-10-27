import AppKit
import FluenceData
import SwiftData
import SwiftUI

/// The clipboard's own window: the full manager in Columns, Tabs or Compact. The launcher keeps a glanceable view and
/// a button that opens this.
@MainActor
enum ClipboardWindow {
    private static let window = ToolWindow(
        title: "Clipboard", size: ClipLayout.saved.size, minSize: ClipLayout.saved.minSize, autosaveName: "FluenceClipboardWindow"
    ) { close in
        // A tool window is hosted outside the launcher's view tree, so it is given the store itself.
        let browser = ClipboardBrowser(embedded: false, dismiss: close).environment(\.wdWindowed, true)
        if let container = ClipboardMonitor.shared.context?.container { return AnyView(browser.modelContainer(container)) }
        return AnyView(browser)
    }

    static func show() {
        window.show()
        window.apply(size: ClipLayout.saved.size, minSize: ClipLayout.saved.minSize, resize: false)
    }

    /// The window follows the layout: Columns wants width, Compact is a narrow strip.
    static func apply(_ layout: ClipLayout) {
        window.apply(size: layout.size, minSize: layout.minSize, resize: true)
    }
}

// MARK: - Registration and options

struct ClipboardOptions: View {
    @State private var monitor = ClipboardMonitor.shared
    @State private var confirmClear = false
    @State private var newSite = ""
    @AppStorage(ClipLayout.storageKey) private var layout = ClipLayout.column.rawValue

    var body: some View {
        // Read here, in the body itself, so Settings refreshes when the watcher starts or stops.
        let status = monitor.isRunning ? "Running (process \(monitor.servicePID.map(String.init) ?? "…"))" : "Not running"
        Section {
            Picker("Window layout", selection: $layout) {
                ForEach(ClipLayout.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .accessibilityIdentifier("clipboard-opt-layout")
            Picker("Color format", selection: Binding(get: { monitor.defaultColorFormat }, set: { monitor.defaultColorFormat = $0 })) {
                ForEach(ColorFormat.Group.allCases, id: \.self) { group in
                    Section(group.rawValue) {
                        ForEach(ColorFormat.allCases.filter { $0.group == group }) { Text($0.title).tag($0) }
                    }
                }
            }
            .accessibilityIdentifier("clipboard-opt-color")
            Toggle("Remove tracking from copied links", isOn: Binding(get: { monitor.cleanLinks }, set: { monitor.cleanLinks = $0 }))
                .accessibilityIdentifier("clipboard-opt-clean")
        } header: {
            Text("Columns")
        } footer: {
            Text("Everything you copy is sorted into Text, Code, Links, Files, Media and Colors. A color is copied and pasted in the format chosen here unless you pick another from its menu. Links lose utm_*, fbclid, gclid and similar tracking when they are recorded.")
        }

        Section {
            Toggle("Pause recording", isOn: $monitor.isPaused)
                .accessibilityIdentifier("clipboard-opt-pause")
            Picker("Keep up to", selection: Binding(get: { monitor.maxItems }, set: { monitor.maxItems = $0 })) {
                ForEach([100, 250, 500, 1000, 5000], id: \.self) { Text("\($0.formatted()) items").tag($0) }
            }
            .accessibilityIdentifier("clipboard-opt-max")
            Picker("Keep for", selection: Binding(get: { monitor.maxAgeDays }, set: { monitor.maxAgeDays = $0 })) {
                Text("Forever").tag(0)
                Text("1 week").tag(7)
                Text("1 month").tag(30)
                Text("3 months").tag(90)
            }
            .accessibilityIdentifier("clipboard-opt-age")
            HStack {
                Spacer()
                Button("Clear History…") { confirmClear = true }
                    .accessibilityIdentifier("clipboard-opt-clear")
            }
        } header: {
            Text("History")
        } footer: {
            Text("Pinned items are always kept. Files and folders are kept as references to where they are, never copied; pictures are stored once, only as long as the history keeps them.")
        }

        Section {
            Toggle("Skip things that look like secrets", isOn: Binding(get: { monitor.skipSecrets }, set: { monitor.skipSecrets = $0 }))
                .accessibilityIdentifier("clipboard-opt-secrets")
            Toggle("Never record adult links", isOn: Binding(get: { monitor.blockAdultLinks }, set: { monitor.blockAdultLinks = $0 }))
                .accessibilityIdentifier("clipboard-opt-adult")
            ForEach(monitor.excludedSites, id: \.self) { site in
                LabeledContent {
                    Button(role: .destructive) { monitor.excludedSites.removeAll { $0 == site } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop excluding \(site)")
                } label: {
                    Label(site, systemImage: "globe")
                }
                .accessibilityIdentifier("clip-excluded:" + site)
            }
            HStack {
                TextField("Exclude a site, like bank.com", text: $newSite)
                    .onSubmit(addSite)
                    .accessibilityIdentifier("clipboard-opt-site-field")
                Button("Exclude", action: addSite)
                    .disabled(newSite.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("clipboard-opt-site-add")
            }
            ForEach(monitor.ignoredApps, id: \.self) { id in
                LabeledContent {
                    Button(role: .destructive) { monitor.ignoredApps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop ignoring \(SourceNames.name(for: id) ?? id)")
                } label: {
                    Label(SourceNames.name(for: id) ?? id, systemImage: "nosign")
                }
                .accessibilityIdentifier("clip-ignored:" + id)
            }
            HStack {
                Spacer()
                Button("Ignore an App…") { chooseAppToIgnore() }
                    .accessibilityIdentifier("clipboard-opt-ignore")
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Nothing here is ever stored. Copies from password managers (1Password, Bitwarden, KeePassXC, Keychain…) and anything an app marks secret or temporary are never recorded, nor are API keys, tokens, private keys and card numbers, adult links, links to the sites you exclude, or copies made on their pages in Chromium browsers.")
        }

        Section {
            LabeledContent("Watcher") {
                Text(status)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("clipboard-opt-status")
            }
        } header: {
            Text("Background service")
        } footer: {
            Text("The watcher is a separate process that exists only while this tool is on. Turning the tool off ends it.")
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { monitor.clearHistory() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Everything except pinned items is deleted.")
        }
    }

    private func addSite() {
        let site = newSite.trimmingCharacters(in: .whitespaces).lowercased()
        guard !site.isEmpty else { return }
        if !monitor.excludedSites.contains(site) { monitor.excludedSites.append(site) }
        newSite = ""
    }

    private func chooseAppToIgnore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Ignore"
        panel.message = "Choose an app whose copies should never be recorded"
        panel.begin { response in
            guard response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            Task { @MainActor in if !monitor.ignoredApps.contains(id) { monitor.ignoredApps.append(id) } }
        }
    }
}

extension LauncherTool {
    @MainActor static let clipboard = LauncherTool(
        id: "clipboard", title: "Clipboard History", summary: "Everything you copy, sorted into text, code, links, files, media and colors",
        symbol: "doc.on.clipboard", tint: .teal,
        keywords: ["clipboard", "clip", "pasteboard", "paste", "copy history", "history", "colors", "code", "links", "media", "pins"],
        screen: { dismiss in AnyView(ClipboardBrowser(embedded: true, dismiss: dismiss)) },
        options: { AnyView(ClipboardOptions()) }
    )
}
