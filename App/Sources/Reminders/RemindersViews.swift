import AppKit
import SwiftUI

// MARK: - Access

/// Shown instead of the content until macOS has let Fluence read Reminders.
private struct RemindersAccessCard: View {
    @State private var store = RemindersStore.shared

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checklist").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(store.access == .denied ? "Reminders access is off" : "Fluence needs access to Reminders")
                .font(.headline)
            Text("Your reminders stay on this Mac and in iCloud. Fluence only reads and changes them when you ask.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if store.access == .denied {
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") { NSWorkspace.shared.open(url) }
                }
                .accessibilityIdentifier("reminders-open-privacy")
            } else {
                Button("Allow Access") { Task { await store.ensureAccess() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("reminders-allow")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func listColor(_ hex: String?) -> Color {
    guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return .secondary }
    return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

private func priorityMarks(_ priority: Int) -> String {
    switch priority {
    case 1...4: "!!!"
    case 5: "!!"
    case 6...9: "!"
    default: ""
    }
}

// MARK: - List

/// Every incomplete reminder, broken out by list the way Reminders shows them.
struct RemindersScreen: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var store = RemindersStore.shared
    @FocusState private var focused: Bool
    @State private var query = ""
    @AppStorage("remindersScope") private var scopeRaw = Scope.soon.rawValue
    @State private var selection: String?

    private var scope: Scope {
        get { Scope(rawValue: scopeRaw) ?? .soon }
        nonmutating set { scopeRaw = newValue.rawValue }
    }

    enum Scope: String, CaseIterable, Identifiable {
        case soon = "Next 24 hours", scheduled = "Scheduled", all = "All"
        var id: String { rawValue }
    }

    private var items: [ReminderItem] {
        var list = store.incomplete
        switch scope {
        case .soon: let ids = Set(store.upcoming.map(\.id)); list = list.filter { ids.contains($0.id) }
        case .scheduled: list = list.filter { $0.due != nil }
        case .all: break
        }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            list = list.filter { $0.title.lowercased().contains(needle) || $0.notes.lowercased().contains(needle) || $0.listTitle.lowercased().contains(needle) }
        }
        return list.sorted {
            switch ($0.due, $1.due) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    /// Items in groups, in the order of the lists in Reminders.
    private var groups: [(list: ReminderList, items: [ReminderItem])] {
        let all = items
        return store.lists.compactMap { list in
            let members = all.filter { $0.listID == list.id }
            return members.isEmpty ? nil : (list, members)
        }
    }

    private var flat: [ReminderItem] { groups.flatMap(\.items) }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search reminders", text: $query)
                    .focused($focused)
                    .onSubmit { if let item = selected { navigation.path.append(.reminder(item.id)) } }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(characters: ["n"], phases: .down) { press in
                        guard press.modifiers == .command else { return .ignored }
                        navigation.path.append(.reminderForm(ReminderFormSeed()))
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command), let item = selected else { return .ignored }
                        Task { await store.setCompleted(item.id, true) }
                        return .handled
                    }
                Button { navigation.path.append(.reminderForm(ReminderFormSeed())) } label: {
                    Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Add reminder")
                .accessibilityIdentifier("reminders-add-button")
            }
            .contentShape(Rectangle())
            .zIndex(2)

            if store.access != .granted {
                RemindersAccessCard()
            } else {
                Picker("", selection: Binding(get: { scope }, set: { scope = $0 })) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 6)
                .accessibilityIdentifier("reminders-scope")

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                            ForEach(groups, id: \.list.id) { group in
                                HStack(spacing: 8) {
                                    Circle().fill(listColor(group.list.color)).frame(width: 9, height: 9)
                                    Text(group.list.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                    Text("\(group.items.count)").font(.system(size: 11)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
                                ForEach(group.items) { item in
                                    row(item)
                                        .id(item.id)
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                    .overlay {
                        if flat.isEmpty {
                            Text(store.loaded ? (scope == .soon ? "Nothing due in the next 24 hours." : "No reminders.") : "Loading…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            HStack(spacing: 16) {
                Label("Open", systemImage: "return")
                Label("Complete", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "↩"))
                Label("New", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "N"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true; Task { await store.refresh() } }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: flat.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }

    private var selected: ReminderItem? { flat.first { $0.id == selection } ?? flat.first }

    private func row(_ item: ReminderItem) -> some View {
        HStack(spacing: 12) {
            Button { Task { await store.setCompleted(item.id, true) } } label: {
                Image(systemName: "circle").font(.system(size: 19)).foregroundStyle(listColor(item.listColor))
                    .frame(width: 26, height: 26).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(item.title)")
            .accessibilityIdentifier("reminder-complete:" + item.id)

            Button { selection = item.id; navigation.path.append(.reminder(item.id)) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if item.priority > 0 { Text(priorityMarks(item.priority)).font(.system(size: 13, weight: .bold)).foregroundStyle(.orange) }
                        Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    }
                    if item.dueText != nil || !item.notes.isEmpty {
                        Text([item.dueText.map { (item.isOverdue ? "Overdue · " : "") + $0 }, item.notes.isEmpty ? nil : item.notes.split(separator: "\n").first.map(String.init)]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(item.isOverdue && item.id != selection ? Color.red.opacity(0.9) : .secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reminder:" + item.id)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background { if item.id == selection { SelectionHighlight(cornerRadius: 14) } }
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        let ids = flat.map(\.id)
        guard let index = ids.firstIndex(where: { $0 == selection }) else { return .ignored }
        let target = index + delta
        if ids.indices.contains(target) { selection = ids[target] }
        return .handled
    }
}

// MARK: - Detail

struct ReminderDetailScreen: View {
    let id: String
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var store = RemindersStore.shared
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                Spacer()
            }

            if let item = store.item(id: id) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "circle").font(.system(size: 22)).foregroundStyle(listColor(item.listColor))
                            Text(item.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            if let due = item.dueText {
                                detailRow("calendar", (item.isOverdue ? "Overdue · " : "") + due, tint: item.isOverdue ? .red : nil)
                            }
                            if let repeatSummary = item.repeatSummary { detailRow("repeat", repeatSummary) }
                            if let priority = item.priorityLabel { detailRow("exclamationmark.circle", priority + " priority") }
                            ForEach(item.alerts, id: \.self) { detailRow("bell", $0) }
                            HStack(spacing: 10) {
                                Circle().fill(listColor(item.listColor)).frame(width: 10, height: 10).frame(width: 22)
                                Text(item.listTitle)
                            }
                            if let url = item.url {
                                Button { WebOpener.open(url) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "link").frame(width: 22).foregroundStyle(.secondary)
                                        Text(url.absoluteString).lineLimit(1).foregroundStyle(Color.accentColor)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("reminder-link")
                            }
                        }
                        .font(.system(size: 14))

                        if !item.notes.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("NOTES").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                Text(Self.linked(item.notes)).font(.system(size: 14)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .scrollIndicators(.never)

                HStack(spacing: 10) {
                    Button { complete(item) } label: { Label("Complete", systemImage: "checkmark.circle") }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("reminder-detail-complete")
                    Button { navigation.path.append(.reminderForm(ReminderFormSeed(editingID: item.id))) } label: { Label("Edit", systemImage: "pencil") }
                        .accessibilityIdentifier("reminder-detail-edit")
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app")); dismiss() } label: {
                        Label("Open Reminders", systemImage: "arrow.up.forward.app")
                    }
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                        .accessibilityIdentifier("reminder-detail-delete")
                }
                .padding(.leading, 48)
                .padding(.trailing, 10)
                .confirmationDialog("Delete this reminder?", isPresented: $confirmDelete) {
                    Button("Delete", role: .destructive) {
                        Task { await store.delete(id); navigation.path.removeLast() }
                    }
                }
            } else {
                Text(store.loaded ? "This reminder is no longer there." : "Loading…")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar(.hidden)
        .onAppear { Task { await store.refresh() } }
    }

    private func detailRow(_ symbol: String, _ text: String, tint: Color? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
            Text(text).foregroundStyle(tint ?? .primary)
        }
    }

    private func complete(_ item: ReminderItem) {
        Task {
            await store.setCompleted(item.id, true)
            navigation.path.removeLast()
        }
    }

    /// Notes with web addresses turned into links.
    private static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let ns = text as NSString
        for match in detector?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            guard let url = match.url, let range = Range(match.range, in: text), let attributed = Range(range, in: result) else { continue }
            result[attributed].link = url
        }
        return result
    }
}

// MARK: - Add / edit

struct ReminderFormSeed: Hashable {
    var editingID: String?
    var title = ""
    var nonce = UUID()
}

struct ReminderFormScreen: View {
    let seed: ReminderFormSeed
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var store = RemindersStore.shared
    @State private var draft = ReminderDraft()
    @State private var error: String?
    @State private var saving = false
    @State private var suggestion: (phrase: String, date: Date, hasTime: Bool)?
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                Text(seed.editingID == nil ? "New Reminder" : "Edit Reminder").font(.title2.weight(.semibold))
                Spacer()
            }

            if store.access != .granted {
                RemindersAccessCard()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        field("Title") {
                            TextField("Title", text: $draft.title)
                                .textFieldStyle(.plain).font(.system(size: 16, weight: .medium))
                                .focused($titleFocused)
                                .onSubmit { save() }
                                .accessibilityIdentifier("reminder-title")
                        }
                        if let suggestion {
                            Button { apply(suggestion) } label: {
                                Label("Due \(suggestion.phrase)?  Use it", systemImage: "calendar.badge.plus")
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10).frame(height: 28)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reminder-date-suggestion")
                        }
                        field("Notes") {
                            TextField("Notes", text: $draft.notes, axis: .vertical)
                                .textFieldStyle(.plain).lineLimit(2...6)
                                .accessibilityIdentifier("reminder-notes")
                        }
                        field("URL") {
                            TextField("https://", text: $draft.urlText).textFieldStyle(.plain)
                                .accessibilityIdentifier("reminder-url")
                        }

                        group {
                            Toggle(isOn: $draft.hasDate.animation()) { Label("Date", systemImage: "calendar") }
                                .accessibilityIdentifier("reminder-has-date")
                            if draft.hasDate {
                                DatePicker("", selection: $draft.date, displayedComponents: .date).labelsHidden()
                                Toggle(isOn: $draft.hasTime.animation()) { Label("Time", systemImage: "clock") }
                                    .accessibilityIdentifier("reminder-has-time")
                                if draft.hasTime {
                                    DatePicker("", selection: $draft.date, displayedComponents: .hourAndMinute).labelsHidden()
                                }
                            }
                        }

                        if draft.hasDate {
                            group {
                                Picker(selection: $draft.repeatRule) {
                                    ForEach(ReminderDraft.Repeat.allCases) { Text($0.rawValue).tag($0) }
                                } label: { Label("Repeat", systemImage: "repeat") }
                                Picker(selection: $draft.alert) {
                                    ForEach(ReminderDraft.Alert.allCases) { Text($0.rawValue).tag($0) }
                                } label: { Label("Early reminder", systemImage: "bell") }
                            }
                        }

                        group {
                            Picker(selection: $draft.priority) {
                                Text("None").tag(0)
                                Text("Low").tag(9)
                                Text("Medium").tag(5)
                                Text("High").tag(1)
                            } label: { Label("Priority", systemImage: "exclamationmark.circle") }
                            .accessibilityIdentifier("reminder-priority")
                            Picker(selection: $draft.listID) {
                                ForEach(store.lists.filter(\.allowsModifications)) { Text($0.title).tag($0.id) }
                            } label: { Label("List", systemImage: "list.bullet") }
                            .accessibilityIdentifier("reminder-list")
                        }

                        if let error { Text(error).font(.callout).foregroundStyle(.red) }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)

                HStack {
                    Text("Syncs to your other devices through iCloud").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { navigation.path.removeLast() }
                        .keyboardShortcut(.cancelAction)
                    Button(seed.editingID == nil ? "Add Reminder" : "Save") { save() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("reminder-save")
                }
                .padding(.leading, 48)
                .padding(.trailing, 10)
            }
        }
        .toolbar(.hidden)
        .task {
            _ = await store.ensureAccess()
            if let id = seed.editingID, let existing = store.draft(for: id) {
                draft = existing
            } else {
                draft.listID = store.defaultListID
                draft.title = seed.title
            }
            if draft.listID.isEmpty { draft.listID = store.defaultListID }
            // A prefilled title keeps the caret out of it, so Return adds the reminder as it is.
            titleFocused = draft.title.isEmpty
            detectDate()
            // "remind me to call mom tomorrow 3pm": the date in the sentence is taken as the due date.
            if !seed.title.isEmpty, seed.editingID == nil, let found = suggestion { apply(found) }
        }
        .onChange(of: draft.title) { _, _ in detectDate() }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel(label)
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Spots "tomorrow 3pm" or "Friday" in the title and offers to use it as the date.
    private func detectDate() {
        guard !draft.hasDate, seed.editingID == nil else { suggestion = nil; return }
        let text = draft.title
        guard text.count >= 4, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              let date = match.date, date > Date().addingTimeInterval(-60) else { suggestion = nil; return }
        let phrase = (text as NSString).substring(with: match.range)
        // A time in the phrase means the reminder has a time; a bare day doesn't.
        let digits = phrase.range(of: #"\d{1,2}(:\d{2})?\s*(am|pm)|\d{1,2}:\d{2}|noon|midnight|morning|evening|tonight"#, options: [.regularExpression, .caseInsensitive]) != nil
        suggestion = (phrase, date, digits)
    }

    private func apply(_ suggestion: (phrase: String, date: Date, hasTime: Bool)) {
        draft.hasDate = true
        draft.hasTime = suggestion.hasTime
        draft.date = suggestion.date
        // Take the date words out of the title, and tidy the leftovers ("call mom" from "call mom tomorrow").
        var title = draft.title.replacingOccurrences(of: suggestion.phrase, with: "", options: [.caseInsensitive])
        title = title.replacingOccurrences(of: #"\b(on|at|by|for)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        // "remind me to" is an instruction, not part of the title.
        title = title.replacingOccurrences(of: #"^(remind me( to)?|reminder:?)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        if !title.isEmpty { draft.title = title }
        self.suggestion = nil
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            let result = await store.save(draft, editing: seed.editingID)
            saving = false
            if let result { error = result; return }
            // Back to where it came from: out of the form (and, when adding from the list, into the list).
            // Added from "remind me to …" typed in the launcher: that text has done its job.
            if !seed.title.isEmpty, seed.editingID == nil { navigation.query = "" }
            navigation.path.removeLast()
        }
    }
}
