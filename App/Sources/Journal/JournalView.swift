import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension LauncherTool {
    @MainActor static let journal = LauncherTool(
        id: "journal", title: "Journal",
        summary: "A private daily journal with a calendar, templates, prompts, on-this-day memories and mood trends, in plain Markdown files",
        symbol: "book.closed", tint: .brown,
        keywords: ["journal", "diary", "daily", "log", "write today", "mood", "gratitude", "reflection", "morning pages", "on this day", "streak", "notes"],
        screen: { dismiss in AnyView(JournalView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(JournalOptions()) }
    )
}

@MainActor
enum JournalWindow {
    private static let window = ToolWindow(
        title: "Journal", size: NSSize(width: 1180, height: 780), minSize: NSSize(width: 820, height: 500),
        autosaveName: "FluenceJournalWindow"
    ) { close in AnyView(JournalView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

let journalMoods: [(value: Int, emoji: String, name: String)] = [(1, "😞", "Rough"), (2, "😕", "Low"), (3, "😐", "Okay"), (4, "🙂", "Good"), (5, "😄", "Great")]

func journalMoodColor(_ mood: Int?) -> Color {
    switch mood {
    case 1: Color(light: 0xC62828, dark: 0xFF6B6B)
    case 2: Color(light: 0xD9730D, dark: 0xFFA14D)
    case 3: Color(light: 0xB59B00, dark: 0xE8CF4A)
    case 4: Color(light: 0x4C9A2A, dark: 0x8AD65C)
    case 5: Color(light: 0x1E8E3E, dark: 0x57D17A)
    default: Color.secondary.opacity(0.5)
    }
}

struct JournalOptions: View {
    @AppStorage(JournalController.lockKey) private var lock = false
    @AppStorage(JournalController.showPromptKey) private var showPrompt = true
    @AppStorage(JournalController.defaultTemplateKey) private var template = "blank"
    @State private var store = JournalStore.shared

    var body: some View {
        Section {
            Picker("New days start with", selection: $template) {
                ForEach(store.templates) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("jr-setting-template")
            Toggle("Show a writing prompt above the entry", isOn: $showPrompt).accessibilityIdentifier("jr-setting-prompt")
        } header: { Text("Writing") } footer: {
            Text("A day only becomes an entry once you add something to it. A template left untouched is not saved.")
        }
        Section {
            Toggle("Ask for Touch ID or my password to open the journal", isOn: $lock).accessibilityIdentifier("jr-setting-lock")
        } header: { Text("Privacy") } footer: {
            Text("The lock covers the journal screens in Fluence. The entries are plain files readable only by your account; use FileVault to protect them if your Mac is lost.")
        }
        Section {
            Button("Show Journal Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([JournalStore.shared.directory]) }
            Button("Export Everything as One Markdown File…") { JournalExport.exportAll() }
        } header: { Text("Your files") } footer: {
            Text("Each day is a Markdown file named by its date, with the mood and tags in a small header. You can open, edit or back them up with any app; Fluence rereads the folder when you come back to it.")
        }
        Section("Writing tips") {
            Label("⌘B bold, ⌘I italic, ⌘K link, Tab indents a list, Return continues one. Type - [ ] for a checkbox.", systemImage: "keyboard")
            Label("The calendar dots show your mood each day. Click any day to read or write it.", systemImage: "calendar")
            Label("“On this day” brings back what you wrote on the same date in earlier years.", systemImage: "clock.arrow.circlepath")
        }
    }
}

// MARK: - Export

@MainActor
enum JournalExport {
    static func exportAll(from: String? = nil, to: String? = nil, name: String = "journal.md") {
        let store = JournalStore.shared
        if !store.loaded { store.reload() }
        let result = store.exportMarkdown(from: from, to: to)
        guard result.count > 0 else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.plainText]
        AppDelegate.shared?.suspendLauncher()
        defer { AppDelegate.shared?.resumeLauncher() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? result.text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func exportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        AppDelegate.shared?.suspendLauncher()
        defer { AppDelegate.shared?.resumeLauncher() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = JournalStore.shared.exportFiles(to: url)
    }
}

// MARK: - Main view

struct JournalView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var controller = JournalController.shared
    @State private var store = JournalStore.shared
    @State private var lock = JournalLock.shared
    @Environment(LauncherNavigation.self) private var navigation
    @State private var tab = Tab.write
    @State private var month = Date()

    enum Tab: Hashable { case write, trends, browse }

    var body: some View {
        VStack(spacing: 10) {
            header
            if lock.isLocked { lockedCard }
            else {
                if !embedded {
                    WDSegmented(options: [(Tab.write, "Write"), (.trends, "Trends"), (.browse, "Browse")], selection: $tab, identifier: "jr-tab")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                switch embedded ? Tab.write : tab {
                case .write: writeLayout
                case .trends: JournalTrends(store: store)
                case .browse: JournalBrowse(store: store) { day in controller.open(day); month = JournalCalendar.date(day) ?? month; tab = .write }
                }
            }
        }
        .wdRoot()
        .toolbar(.hidden)
        .task {
            if lock.enabled { await lock.unlock() }
            controller.start()
        }
        .onAppear { if !lock.isLocked { controller.start() } }
        .onDisappear { controller.flush(); if lock.enabled { lock.lock() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in controller.reloadFromDisk() }
        .onChange(of: lock.isLocked) { if !lock.isLocked { controller.start() } }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Journal").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("jr-subtitle")
            }
            Spacer(minLength: 6)
            if embedded { OpenInWindowButton(title: "Open Journal", identifier: "jr-open-window") { JournalWindow.show() } }
            else {
                Menu {
                    Button("All entries as one Markdown file…") { JournalExport.exportAll() }
                    Button("This year…") { let y = String(JournalCalendar.today.prefix(4)); JournalExport.exportAll(from: y + "-01-01", to: y + "-12-31", name: "journal-\(y).md") }
                    Button("Last 30 days…") { JournalExport.exportAll(from: JournalCalendar.shifted(JournalCalendar.today, days: -29), name: "journal-30-days.md") }
                    Divider()
                    Button("Separate files into a folder…") { JournalExport.exportFolder() }
                    Button("Show journal folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.directory]) }
                } label: {
                    HStack(spacing: 5) { Image(systemName: "square.and.arrow.up").font(.system(size: 11, weight: .semibold)); Text("Export").font(.system(size: 12, weight: .semibold)) }
                }
                .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("jr-export")
            }
        }
    }

    private var subtitle: String {
        guard store.loaded else { return "Opening…" }
        let s = store.stats
        if s.entries == 0 { return "Your first entry is one sentence away" }
        var parts = [wdPlural(s.entries, "entry").replacingOccurrences(of: "entrys", with: "entries"), "\(s.words.formatted()) words"]
        if s.currentStreak > 0 { parts.append("\(s.currentStreak)-day streak") }
        return parts.joined(separator: " · ")
    }

    private var lockedCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 30, weight: .light)).foregroundStyle(WDStyle.tertiary)
            Text("The journal is locked").font(.system(size: 15, weight: .semibold))
            if let f = lock.failure { Text(f).font(.system(size: 12)).foregroundStyle(WDStyle.danger).multilineTextAlignment(.center).frame(maxWidth: 380) }
            WDButton(title: lock.checking ? "Checking…" : "Unlock", symbol: "touchid", prominent: true, id: "jr-unlock") { Task { await lock.unlock() } }.disabled(lock.checking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Write

    private var writeLayout: some View {
        HStack(alignment: .top, spacing: 10) {
            JournalSidebar(store: store, controller: controller, month: $month, compact: embedded)
                .frame(width: embedded ? 236 : 290)
            JournalWritePane(controller: controller, store: store, embedded: embedded)
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Sidebar: calendar, on this day

struct JournalSidebar: View {
    let store: JournalStore
    let controller: JournalController
    @Binding var month: Date
    let compact: Bool

    private let weekdays: [String] = {
        let cal = Calendar.current
        let symbols = cal.veryShortWeekdaySymbols
        return (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
    }()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                calendar
                if !compact { statCards }
                onThisDay
            }
            .padding(.bottom, compact ? 44 : 4)
        }
        .scrollIndicators(.never)
    }

    private var calendar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.system(size: 13, weight: .semibold)).accessibilityIdentifier("jr-month")
                Spacer()
                navButton("chevron.left", "Previous month", "jr-prev-month") { month = Calendar.current.date(byAdding: .month, value: -1, to: month) ?? month }
                navButton("circle.fill", "Today", "jr-today") { month = Date(); controller.open(JournalCalendar.today) }
                navButton("chevron.right", "Next month", "jr-next-month") { month = Calendar.current.date(byAdding: .month, value: 1, to: month) ?? month }
            }
            HStack(spacing: 0) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, d in
                    Text(d).font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary).frame(maxWidth: .infinity)
                }
            }
            let cells = JournalCalendar.monthGrid(for: month)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, key in
                    if let key { dayCell(key) } else { Color.clear.frame(height: compact ? 28 : 32) }
                }
            }
        }
        .padding(10)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func navButton(_ symbol: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: symbol == "circle.fill" ? 6 : 10, weight: .bold)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func dayCell(_ key: String) -> some View {
        let info = store.day(key)
        let isToday = key == JournalCalendar.today
        let isSelected = key == controller.day
        let future = key > JournalCalendar.today
        let number = Int(key.suffix(2)) ?? 0
        return Button { controller.open(key) } label: {
            VStack(spacing: 1) {
                Text("\(number)").font(.system(size: 12, weight: isToday ? .bold : .regular)).foregroundStyle(isSelected ? Color.white : (future ? WDStyle.tertiary : Color.primary))
                Circle().fill(info == nil ? Color.clear : (info?.mood == nil ? WDStyle.tertiary : journalMoodColor(info?.mood))).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity).frame(height: compact ? 28 : 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? WDStyle.accent : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isToday && !isSelected ? WDStyle.accent : Color.clear, lineWidth: 1.2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(JournalCalendar.title(key) + (info.map { ", \($0.words) words" } ?? ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("jr-day-" + key)
    }

    private var statCards: some View {
        let s = store.stats
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            stat("Streak", "\(s.currentStreak) d", sub: "best \(s.longestStreak)")
            stat("Entries", "\(s.entries)", sub: "\(s.words.formatted()) words")
            stat("Avg mood", s.averageMood.map { String(format: "%.1f", $0) } ?? "–", sub: "of 5")
            stat("Avg length", "\(s.averageWords)", sub: "words")
        }
    }

    private func stat(_ title: String, _ value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(sub).font(.system(size: 10)).foregroundStyle(WDStyle.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var onThisDay: some View {
        let memories = JournalCalendar.sameDay(as: controller.day, in: store.dayKeys)
        if !memories.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                WDLabel("On this day")
                ForEach(memories.prefix(compact ? 3 : 6), id: \.self) { key in
                    let info = store.day(key)
                    Button { controller.open(key); month = JournalCalendar.date(key) ?? month } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(yearsAgo(key)).font(.system(size: 11, weight: .semibold))
                                if let mood = info?.mood, let m = journalMoods.first(where: { $0.value == mood }) { Text(m.emoji).font(.system(size: 11)) }
                                Spacer()
                                Text(key).font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                            }
                            Text(info?.preview ?? "").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(compact ? 2 : 3).multilineTextAlignment(.leading)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("jr-memory-" + key)
                }
            }
        } else if !compact {
            Text("Entries from the same date in earlier years show up here.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func yearsAgo(_ key: String) -> String {
        let years = (Int(JournalCalendar.today.prefix(4)) ?? 0) - (Int(key.prefix(4)) ?? 0)
        return years == 1 ? "1 year ago" : "\(years) years ago"
    }
}

// MARK: - Write pane

struct JournalWritePane: View {
    @Bindable var controller: JournalController
    let store: JournalStore
    let embedded: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @AppStorage(MDPrefs.fontSizeKey) private var fontSize = 13
    @AppStorage(MDPrefs.wrapKey) private var wraps = true
    @AppStorage("markdownMonospaced") private var monospaced = true
    @AppStorage(MDPrefs.continueListsKey) private var continueLists = true
    @AppStorage(MDPrefs.spellKey) private var spellcheck = false
    @AppStorage(MDPrefs.serifKey) private var serif = false
    @AppStorage(MDPrefs.previewSizeKey) private var previewSize = 16
    @AppStorage(JournalController.showPromptKey) private var showPrompt = true
    @State private var prompt: String?
    @State private var previewHandle = MDPreviewHandle()
    @State private var html = MDOutput()
    @State private var savingTemplate = false
    @State private var templateName = ""

    private var dayPrompt: String { prompt ?? JournalPrompts.prompt(for: controller.day) }

    var body: some View {
        VStack(spacing: 8) {
            titleRow
            controlsRow
            if showPrompt { promptRow }
            formatRow
            ZStack {
                if controller.preview && !embedded { previewPane } else { editorPane }
            }
            .frame(maxHeight: .infinity)
            statusRow
        }
        .padding(.bottom, embedded ? 40 : 0)
        .onChange(of: controller.day) { prompt = nil }
        .onChange(of: controller.preview) { if controller.preview { html = MarkdownEngine.render(controller.text) } }
        .onChange(of: controller.text) { if controller.preview && !embedded { html = MarkdownEngine.render(controller.text) } }
    }

    // MARK: Pieces

    private var titleRow: some View {
        HStack(spacing: 6) {
            iconButton("chevron.left", "Previous day", "jr-prev-day") { open(-1) }
            VStack(alignment: .leading, spacing: 0) {
                Text(JournalCalendar.title(controller.day)).font(.system(size: embedded ? 14 : 17, weight: .semibold)).lineLimit(1).accessibilityIdentifier("jr-title")
                if controller.day == JournalCalendar.today { Text("Today").font(.system(size: 10.5, weight: .medium)).foregroundStyle(WDStyle.accent) }
            }
            iconButton("chevron.right", "Next day", "jr-next-day") { open(1) }.disabled(controller.day >= JournalCalendar.today)
            Spacer(minLength: 8)
            moodPicker
        }
    }

    private func open(_ offset: Int) {
        if let key = JournalCalendar.shifted(controller.day, days: offset), key <= JournalCalendar.today { controller.open(key) }
    }

    private func iconButton(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private var moodPicker: some View {
        HStack(spacing: 2) {
            ForEach(journalMoods, id: \.value) { m in
                let selected = controller.mood == m.value
                Button { controller.mood = selected ? nil : m.value } label: {
                    Text(m.emoji).font(.system(size: embedded ? 15 : 17)).frame(width: embedded ? 26 : 30, height: embedded ? 26 : 30)
                        .background(Circle().fill(selected ? journalMoodColor(m.value).opacity(0.28) : Color.clear))
                        .overlay(Circle().strokeBorder(selected ? journalMoodColor(m.value) : Color.clear, lineWidth: 1.5))
                        .opacity(controller.mood == nil || selected ? 1 : 0.45)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).help(m.name).accessibilityLabel("Mood: \(m.name)")
                .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("jr-mood-\(m.value)")
            }
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(store.templates) { t in Button(t.name) { controller.apply(t) } }
                if !store.customTemplates.isEmpty {
                    Divider()
                    Menu("Delete a template") { ForEach(store.customTemplates) { t in Button(t.name, role: .destructive) { store.deleteTemplate(t.id) } } }
                }
                Divider()
                Button("Save this entry as a template…") { templateName = ""; savingTemplate = true }.disabled(controller.text.isEmpty)
            } label: {
                Label("Template", systemImage: "doc.badge.plus").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("jr-template")
            .popover(isPresented: $savingTemplate) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Save as template").font(.headline)
                    WDField(prompt: "Template name", text: $templateName, identifier: "jr-template-name").frame(width: 220).onSubmit(saveTemplate)
                    Text("Dates in the text won't change; use {{date}} where a heading should show the day.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).frame(width: 220, alignment: .leading)
                    HStack { Spacer(); WDButton(title: "Save", prominent: true, action: saveTemplate) }
                }
                .padding(14)
            }
            Menu {
                Button("Today's prompt") { prompt = JournalPrompts.prompt(for: controller.day); controller.insertPrompt(dayPrompt) }
                Button("Another prompt") { let p = JournalPrompts.random(excluding: prompt); prompt = p; controller.insertPrompt(p) }
            } label: { Label("Prompt", systemImage: "lightbulb").font(.system(size: 12, weight: .semibold)) }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("jr-prompt-menu")
            WDField(prompt: "Tags, separated by commas", text: $controller.tagsText, identifier: "jr-tags").frame(maxWidth: 220)
            Spacer(minLength: 4)
            if !embedded {
                WDButton(title: controller.preview ? "Edit" : "Preview", symbol: controller.preview ? "pencil" : "doc.richtext", id: "jr-preview") { controller.preview.toggle() }
                WDIconButton(symbol: "trash", label: "Delete This Entry", tint: WDStyle.danger) { deleteDay() }
                    .disabled(store.day(controller.day) == nil && controller.text.isEmpty && controller.mood == nil)
            }
        }
    }

    private var promptRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "lightbulb").font(.system(size: 11)).foregroundStyle(WDStyle.warn)
            Text(dayPrompt).font(.system(size: 12, design: .serif)).italic().foregroundStyle(WDStyle.secondary).lineLimit(2).accessibilityIdentifier("jr-prompt")
            Spacer(minLength: 4)
            Button { prompt = JournalPrompts.random(excluding: prompt) } label: { Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11)) }
                .buttonStyle(.plain).help("Another prompt").accessibilityLabel("Another prompt").accessibilityIdentifier("jr-shuffle")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(WDStyle.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var formatRow: some View {
        HStack(spacing: 2) {
            fmt("bold", "Bold (⌘B)") { controller.editor.wrap("**", placeholder: "bold") }
            fmt("italic", "Italic (⌘I)") { controller.editor.wrap("*", placeholder: "italic") }
            fmt("textformat.size", "Heading") { controller.editor.heading(2) }
            fmt("list.bullet", "Bulleted list") { controller.editor.togglePrefix("- ") }
            fmt("checklist", "Checklist") { controller.editor.togglePrefix("- [ ] ") }
            fmt("text.quote", "Quote") { controller.editor.togglePrefix("> ") }
            fmt("link", "Link (⌘K)") { controller.editor.link() }
            Spacer()
        }
        .opacity(controller.preview && !embedded ? 0.35 : 1).disabled(controller.preview && !embedded)
    }

    private func fmt(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 28, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private var editorPane: some View {
        MarkdownEditorView(
            text: $controller.text,
            config: MDEditorConfig(fontSize: CGFloat(fontSize), wraps: wraps, monospaced: monospaced, spellcheck: spellcheck, continueLists: continueLists),
            handle: controller.editor, resetToken: controller.resetToken, onCaret: { _, _, _ in }
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
        .accessibilityIdentifier("jr-editor")
    }

    private var previewPane: some View {
        MarkdownPreviewView(html: html.html, properties: [], remoteImages: false, dark: colorScheme == .dark, width: .comfortable, serif: serif, fontSize: previewSize,
                            handle: previewHandle, onLocalLink: { _ in }, onEditBlock: nil)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
            .onAppear { html = MarkdownEngine.render(controller.text) }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Text("\(controller.wordCount) \(controller.wordCount == 1 ? "word" : "words")").accessibilityIdentifier("jr-words")
            Spacer()
            switch controller.saveState {
            case .saved: Label("Saved", systemImage: "checkmark.circle").foregroundStyle(WDStyle.tertiary)
            case .pending: Label("Saving…", systemImage: "ellipsis.circle").foregroundStyle(WDStyle.tertiary)
            case .failed: Label(store.lastError ?? "Couldn't save", systemImage: "exclamationmark.triangle.fill").foregroundStyle(WDStyle.danger)
            }
        }
        .font(.system(size: 11)).foregroundStyle(WDStyle.secondary).accessibilityIdentifier("jr-status")
    }

    private func saveTemplate() {
        store.saveTemplate(name: templateName, body: controller.text.replacingOccurrences(of: JournalCalendar.title(controller.day), with: "{{date}}"))
        savingTemplate = false
    }

    private func deleteDay() {
        wdConfirm(navigation, windowed: windowed, title: "Delete this entry?", message: "The entry for \(JournalCalendar.title(controller.day)) is removed from your journal. This can't be undone.", confirmTitle: "Delete") {
            controller.deleteDay()
        }
    }
}

// MARK: - Trends

struct JournalTrends: View {
    let store: JournalStore
    @State private var range = 90

    var body: some View {
        let series = JournalStats.series(store.days, count: range)
        let stats = store.stats
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    WDSegmented(options: [(30, "30 days"), (90, "90 days"), (365, "Year")], selection: $range, identifier: "jr-range")
                    Spacer()
                }
                HStack(spacing: 8) {
                    card("Current streak", "\(stats.currentStreak) days", "longest \(stats.longestStreak)")
                    card("Entries", "\(stats.entries)", "\(stats.words.formatted()) words in total")
                    card("Average mood", stats.averageMood.map { String(format: "%.1f / 5", $0) } ?? "–", moodSummary(series))
                    card("Best weekday", stats.bestWeekday.map { Calendar.current.weekdaySymbols[$0] } ?? "–", "by average mood")
                }
                chartCard("Mood", note: "Dots are single days; the line is a 7-day average.") { MoodChart(series: series).frame(height: 190) }
                chartCard("Words written", note: range == 365 ? "Each bar is a week." : "Each bar is a day.") { WordsChart(series: series, weekly: range == 365).frame(height: 150) }
                chartCard("Mood by weekday", note: "Needs at least two entries with a mood on that weekday.") { WeekdayChart(values: stats.moodByWeekday).frame(height: 110) }
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("jr-trends")
    }

    private func moodSummary(_ s: [(day: String, mood: Int?, words: Int)]) -> String {
        let moods = s.compactMap(\.mood)
        guard !moods.isEmpty else { return "no moods in this range" }
        return String(format: "%.1f in this range", Double(moods.reduce(0, +)) / Double(moods.count))
    }

    private func card(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(sub).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func chartCard<C: View>(_ title: String, note: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title).font(.system(size: 13, weight: .semibold)); Spacer(); Text(note).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary) }
            content()
        }
        .padding(12)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}

private struct MoodChart: View {
    let series: [(day: String, mood: Int?, words: Int)]
    var body: some View {
        Canvas { context, size in
            let left: CGFloat = 22, bottom: CGFloat = 18
            let plot = CGRect(x: left, y: 4, width: size.width - left - 4, height: size.height - bottom - 8)
            func y(_ v: Double) -> CGFloat { plot.maxY - plot.height * CGFloat((v - 1) / 4) }
            func x(_ i: Int) -> CGFloat { plot.minX + plot.width * CGFloat(i) / CGFloat(max(series.count - 1, 1)) }
            for v in 1...5 {
                var p = Path(); p.move(to: CGPoint(x: plot.minX, y: y(Double(v)))); p.addLine(to: CGPoint(x: plot.maxX, y: y(Double(v))))
                context.stroke(p, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
                context.draw(Text(journalMoods[v - 1].emoji).font(.system(size: 10)), at: CGPoint(x: 9, y: y(Double(v))))
            }
            let moods = series.map(\.mood)
            for (i, m) in moods.enumerated() { if let m { context.fill(Path(ellipseIn: CGRect(x: x(i) - 3, y: y(Double(m)) - 3, width: 6, height: 6)), with: .color(journalMoodColor(m).opacity(0.7))) } }
            var line = Path(); var started = false
            for (i, v) in JournalStats.smoothed(moods).enumerated() {
                guard let v else { started = false; continue }
                let p = CGPoint(x: x(i), y: y(v))
                if started { line.addLine(to: p) } else { line.move(to: p); started = true }
            }
            context.stroke(line, with: .color(WDStyle.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let first = series.first?.day, let last = series.last?.day {
                context.draw(Text(shortDate(first)).font(.system(size: 9.5)).foregroundStyle(.secondary), at: CGPoint(x: plot.minX, y: size.height - 6), anchor: .leading)
                context.draw(Text(shortDate(last)).font(.system(size: 9.5)).foregroundStyle(.secondary), at: CGPoint(x: plot.maxX, y: size.height - 6), anchor: .trailing)
            }
            if moods.compactMap({ $0 }).isEmpty {
                context.draw(Text("Pick a mood on a day and it appears here.").font(.system(size: 12)).foregroundStyle(.secondary), at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
        }
        .accessibilityLabel("Mood over time")
    }
    private func shortDate(_ key: String) -> String { JournalCalendar.date(key)?.formatted(.dateTime.month(.abbreviated).day()) ?? key }
}

private struct WordsChart: View {
    let series: [(day: String, mood: Int?, words: Int)]
    let weekly: Bool
    var body: some View {
        let values: [Int] = weekly ? stride(from: 0, to: series.count, by: 7).map { start in series[start..<min(start + 7, series.count)].reduce(0) { $0 + $1.words } } : series.map(\.words)
        Canvas { context, size in
            let peak = Double(max(values.max() ?? 1, 1))
            let barArea = CGRect(x: 0, y: 2, width: size.width, height: size.height - 4)
            let slot = barArea.width / CGFloat(max(values.count, 1))
            for (i, v) in values.enumerated() where v > 0 {
                let h = barArea.height * CGFloat(Double(v) / peak)
                context.fill(Path(roundedRect: CGRect(x: barArea.minX + CGFloat(i) * slot + slot * 0.12, y: barArea.maxY - h, width: max(1.5, slot * 0.76), height: h), cornerRadius: min(3, slot * 0.2)), with: .color(WDStyle.accent.opacity(0.75)))
            }
            context.draw(Text("peak \(Int(peak)) words").font(.system(size: 9.5)).foregroundStyle(.secondary), at: CGPoint(x: size.width - 2, y: 6), anchor: .trailing)
        }
        .accessibilityLabel("Words written over time")
    }
}

private struct WeekdayChart: View {
    let values: [Double?]
    var body: some View {
        let symbols = Calendar.current.shortWeekdaySymbols
        let order = (0..<7).map { ($0 + Calendar.current.firstWeekday - 1) % 7 }
        Canvas { context, size in
            let slot = size.width / 7
            for (i, d) in order.enumerated() {
                let cx = slot * (CGFloat(i) + 0.5)
                if let v = values[d] {
                    let h = (size.height - 22) * CGFloat((v - 1) / 4)
                    context.fill(Path(roundedRect: CGRect(x: cx - slot * 0.3, y: size.height - 18 - h, width: slot * 0.6, height: max(3, h)), cornerRadius: 4), with: .color(journalMoodColor(Int(v.rounded())).opacity(0.8)))
                    context.draw(Text(String(format: "%.1f", v)).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.primary), at: CGPoint(x: cx, y: size.height - 22 - h), anchor: .bottom)
                } else {
                    context.draw(Text("–").font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: cx, y: size.height - 24))
                }
                context.draw(Text(symbols[d]).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: cx, y: size.height - 6))
            }
        }
        .accessibilityLabel("Average mood by weekday")
    }
}

// MARK: - Browse and search

struct JournalBrowse: View {
    let store: JournalStore
    let open: (String) -> Void
    @State private var query = ""
    @State private var hits: [JournalStore.Hit] = []
    @State private var searching = false
    @State private var tag: String?
    @State private var searchTask: Task<Void, Never>?

    private var allTags: [(String, Int)] {
        Dictionary(grouping: store.days.flatMap(\.tags), by: { $0 }).map { ($0.key, $0.value.count) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    var body: some View {
        VStack(spacing: 8) {
            WDField(prompt: "Search every entry", text: $query, identifier: "jr-search")
                .onChange(of: query) { run() }
            if !allTags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(allTags.prefix(30), id: \.0) { t, n in
                            Button { tag = tag == t ? nil : t } label: {
                                Text("#\(t) \(n)").font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 3)
                                    .background(Capsule().fill(tag == t ? WDStyle.accent : Color.primary.opacity(0.08)))
                                    .foregroundStyle(tag == t ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("jr-tag-" + t)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    if query.isEmpty {
                        ForEach(store.days.filter { tag == nil || $0.tags.contains(tag!) }) { d in row(d.day, d.mood, d.words, d.preview, d.tags) }
                    } else {
                        if searching { ProgressView().controlSize(.small).padding() }
                        ForEach(hits.filter { tag == nil || store.day($0.day)?.tags.contains(tag!) == true }) { h in
                            row(h.day, store.day(h.day)?.mood, store.day(h.day)?.words ?? 0, h.snippet, store.day(h.day)?.tags ?? [])
                        }
                        if !searching && hits.isEmpty { Text("Nothing found for “\(query)”.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(30) }
                    }
                    if store.days.isEmpty { WDEmpty(symbol: "book.closed", title: "No entries yet", message: "Write today's entry and it will appear here.").frame(height: 260) }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ day: String, _ mood: Int?, _ words: Int, _ text: String, _ tags: [String]) -> some View {
        Button { open(day) } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(mood.flatMap { m in journalMoods.first { $0.value == m }?.emoji } ?? "·").font(.system(size: 18)).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(JournalCalendar.title(day)).font(.system(size: 12.5, weight: .semibold))
                        Text("\(words) words").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
                        ForEach(tags.prefix(4), id: \.self) { Text("#\($0)").font(.system(size: 10.5)).foregroundStyle(WDStyle.accent) }
                    }
                    Text(text).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("jr-row-" + day)
    }

    private func run() {
        searchTask?.cancel()
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { hits = []; searching = false; return }
        searching = true
        let q = query
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let found = await store.search(q)
            guard !Task.isCancelled else { return }
            hits = found; searching = false
        }
    }
}
