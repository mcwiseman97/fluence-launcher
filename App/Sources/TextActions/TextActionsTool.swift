import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let textActions = LauncherTool(
        id: "text-actions", title: "Text Actions", summary: "Fix typos, convert money and units, and transform any selected text",
        symbol: "wand.and.stars", tint: .gray,
        keywords: ["text actions", "selection", "fix typos", "spelling", "spell check", "convert", "transform", "case", "currency", "openclip"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { TextActionsController.shared.openPaletteForSelection() },
        options: { AnyView(TextActionsOptions()) }
    )

    @MainActor static let textFix = LauncherTool(
        id: "text-fix", title: "Fix Typos in Selection", summary: "Correct the spelling of the selected text in place",
        symbol: "text.badge.checkmark", tint: .gray,
        keywords: ["fix typos", "fix spelling", "spell check", "autocorrect", "correct"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { TextActionsController.shared.fixSelectionDirectly() }
    )
}

struct TextActionsOptions: View {
    @AppStorage(TextActionsSettings.barKey) private var bar = true
    @AppStorage(TextActionsSettings.barSecondsKey) private var seconds = 8.0
    @AppStorage(TextActionsSettings.keepResultKey) private var keepResult = true
    @AppStorage(TextActionsSettings.currenciesKey) private var currencies = ""
    @AppStorage(TextActionsSettings.autocorrectKey) private var autocorrect = false
    @AppStorage(LiveRates.enabledKey) private var liveRates = true
    @State private var rates = LiveRates.shared
    @State private var excluded = Array(TextActionsSettings.excluded).sorted()
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        Group {
            Section {
                if !trusted {
                    HStack {
                        Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                        Button("Retry") { trusted = AXIsProcessTrusted(); TextActionsController.shared.sync() }
                    }
                }
                LabeledContent("Open all actions") { ShortcutRecorder(id: ShortcutStore.toolKey("text-actions")) }
                LabeledContent("Fix typos in selection") { ShortcutRecorder(id: ShortcutStore.toolKey("text-fix")) }
            } header: { Text("Shortcuts") } footer: {
                Text("Select text in any app, then press the shortcut. Fix typos corrects it in place with no window. The list of actions shows a preview of each result and can convert money and units.")
            }

            Section {
                Toggle("Show a bar when I select text", isOn: $bar)
                    .onChange(of: bar) { _, _ in TextActionsController.shared.sync() }
                    .accessibilityIdentifier("textactions-bar")
                if bar {
                    HStack {
                        Text("Hide after").frame(width: 130, alignment: .leading)
                        Slider(value: $seconds, in: 3...20, step: 1)
                        Text("\(Int(seconds)) s").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                    // Only apps that are installed are listed; the rest stay excluded without cluttering the page.
                    ForEach(excluded.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }, id: \.self) { id in
                        HStack {
                            Text(name(for: id))
                            Spacer()
                            Button { remove(id) } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel("Show the bar in \(name(for: id)) again")
                        }
                    }
                    Menu("Don't show in an app…") {
                        ForEach(runningApps(), id: \.bundleIdentifier) { app in
                            Button(app.localizedName ?? app.bundleIdentifier ?? "App") { add(app.bundleIdentifier) }
                        }
                    }
                }
            } header: { Text("Selection bar") } footer: {
                Text("A small bar appears next to text you select, with a typo fix, conversions and the most useful actions. It never appears in password fields, and terminals and code editors are left out by default.")
            }

            Section {
                Toggle("Correct typos as I type", isOn: $autocorrect)
                    .onChange(of: autocorrect) { _, _ in TypingAssist.shared.sync() }
                    .accessibilityIdentifier("textactions-autocorrect")
            } header: { Text("Spelling") } footer: {
                Text("When you finish a word (with a space or punctuation), an obvious typo is fixed in place. Press Backspace right after to undo it, and that word is left alone from then on. Names, links, paths, code and the apps in the list above are never touched.")
            }

            Section {
                Toggle("Keep the result on the clipboard", isOn: $keepResult)
            } header: { Text("Results") } footer: {
                Text("A result replaces your selection and is also left on the clipboard, so you can paste it again. Turn this off to put your previous clipboard back.")
            }

            Section {
                TextField("Show first (e.g. EUR, GBP, JPY)", text: $currencies)
                    .accessibilityIdentifier("textactions-currencies")
                Toggle("Use live exchange rates", isOn: Binding(get: { liveRates }, set: { liveRates = $0; LiveRates.shared.setEnabled($0) }))
                if liveRates {
                    HStack {
                        Text(statusText).foregroundStyle(.secondary)
                        Spacer()
                        Button("Refresh") { rates.refresh() }.disabled(rates.isRefreshing)
                    }
                }
            } header: { Text("Money") } footer: {
                Text("Select an amount like $50, 100 euros or 2.5k GBP to see it in other currencies. Live rates are one small download (no text of yours is sent); without them, built-in approximate rates are used.")
            }
        }
        .onAppear { trusted = AXIsProcessTrusted(); excluded = Array(TextActionsSettings.excluded).sorted() }
    }

    private var statusText: String {
        if rates.isRefreshing { return "Updating…" }
        if rates.lastFailed { return "Couldn't update. Using the last rates." }
        if let date = rates.updatedAt { return "Updated " + date.formatted(.relative(presentation: .named)) }
        return "Not updated yet"
    }

    private func name(for id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !excluded.contains($0.bundleIdentifier!)
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func save() { UserDefaults.standard.set(excluded, forKey: TextActionsSettings.excludedKey) }
    private func add(_ id: String?) { if let id, !excluded.contains(id) { excluded.append(id); excluded.sort(); save() } }
    private func remove(_ id: String) { excluded.removeAll { $0 == id }; save() }
}
