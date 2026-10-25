import SwiftUI

/// One to-do opened for editing: title, due date and time, repeat, alert, priority, list, a note and a link.
/// Saves back to Reminders when "Save" is pressed.
struct NotchTodoDetail: View {
    let id: String
    let lists: [ReminderList]
    let close: () -> Void

    private let reminders = NotchController.shared.services.reminders
    @State private var draft = ReminderDraft()
    @State private var loaded = false
    @State private var saving = false
    @State private var problem: String?
    @State private var holding = false
    @FocusState private var notesFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NotchIconButton(symbol: "chevron.left", label: String(localized: "Back"), size: 30, identifier: "notch-todo-detail-back", action: close)
                NotchTextField(prompt: String(localized: "Title"), text: $draft.title, identifier: "notch-todo-detail-title", onSubmit: save)
                NotchPillButton(title: String(localized: "Save"), symbol: "checkmark", tint: .orange, prominent: true,
                                identifier: "notch-todo-detail-save", action: save)
                    .disabled(saving || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            NotchCard {
                if loaded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            notesField
                            NotchTextField(prompt: String(localized: "Link"), text: $draft.urlText, identifier: "notch-todo-detail-link")
                            dateRow
                            HStack(spacing: 8) {
                                picker(String(localized: "Repeat"), symbol: "repeat", selection: $draft.repeatRule, id: "notch-todo-detail-repeat") { $0.rawValue }
                                    .disabled(!draft.hasDate)
                                picker(String(localized: "Alert"), symbol: "bell", selection: $draft.alert, id: "notch-todo-detail-alert") { $0.rawValue }
                                    .disabled(!draft.hasDate)
                            }
                            HStack(spacing: 8) {
                                priorityMenu
                                listMenu
                            }
                            if let problem {
                                Text(problem).font(.system(size: 11)).foregroundStyle(.orange)
                                    .accessibilityIdentifier("notch-todo-detail-problem")
                            }
                        }
                        .padding(2)
                    }
                    .scrollIndicators(.never)
                } else {
                    Text("This to-do is no longer in Reminders.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            if let existing = reminders.notchDraft(for: id) { draft = existing; loaded = true }
            // Keep the notch open until the to-do is saved or dismissed, so picking a board list can't lose the edit.
            if !holding { holding = true; NotchController.shared.holdCount += 1 }
        }
        .onDisappear {
            if holding { holding = false; NotchController.shared.holdCount -= 1 }
        }
    }

    private var notesField: some View {
        TextField("", text: $draft.notes, prompt: Text(String(localized: "Add a note")).foregroundStyle(.primary.opacity(0.35)), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(3...6)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(notesFocused ? 0.12 : 0.07)))
            .focused($notesFocused)
            .onChange(of: notesFocused) { _, value in NotchController.shared.isEditing = value }
            .accessibilityLabel(String(localized: "Note"))
            .accessibilityIdentifier("notch-todo-detail-notes")
    }

    private var dateRow: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $draft.hasDate.animation(.smooth)) { Label(String(localized: "Date"), systemImage: "calendar").font(.system(size: 11.5, weight: .medium)) }
                .toggleStyle(.switch).controlSize(.mini)
                .accessibilityIdentifier("notch-todo-detail-hasdate")
            if draft.hasDate {
                DatePicker("", selection: $draft.date, displayedComponents: draft.hasTime ? [.date, .hourAndMinute] : [.date])
                    .labelsHidden().datePickerStyle(.compact).fixedSize()
                    .accessibilityIdentifier("notch-todo-detail-date")
                Toggle(isOn: $draft.hasTime) { Label(String(localized: "Time"), systemImage: "clock").font(.system(size: 11.5, weight: .medium)) }
                    .toggleStyle(.switch).controlSize(.mini)
                    .accessibilityIdentifier("notch-todo-detail-hastime")
            }
            Spacer(minLength: 0)
        }
    }

    private var priorityMenu: some View {
        let options: [(String, Int)] = [(String(localized: "No Priority"), 0), (String(localized: "Low"), 9), (String(localized: "Medium"), 5), (String(localized: "High"), 1)]
        let current = options.first { $0.1 == normalizedPriority }?.0 ?? options[0].0
        return Menu {
            ForEach(options, id: \.1) { option in Button(option.0) { draft.priority = option.1 } }
        } label: { chip(current, symbol: "exclamationmark.3") }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityIdentifier("notch-todo-detail-priority")
    }

    private var normalizedPriority: Int {
        switch draft.priority { case 1...4: 1; case 5: 5; case 6...9: 9; default: 0 }
    }

    private var listMenu: some View {
        Menu {
            ForEach(lists.filter(\.allowsModifications)) { list in Button(list.title) { draft.listID = list.id } }
        } label: { chip(lists.first { $0.id == draft.listID }?.title ?? String(localized: "List"), symbol: "list.bullet") }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityIdentifier("notch-todo-detail-list")
    }

    private func picker<T: Hashable & CaseIterable>(_ title: String, symbol: String, selection: Binding<T>, id: String,
                                                    label: @escaping (T) -> String) -> some View where T.AllCases: RandomAccessCollection {
        Menu {
            ForEach(Array(T.allCases), id: \.self) { value in Button(label(value)) { selection.wrappedValue = value } }
        } label: { chip(label(selection.wrappedValue), symbol: symbol) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityIdentifier(id)
    }

    private func chip(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
    }

    private func save() {
        guard !saving, loaded else { return }
        saving = true
        problem = nil
        Task {
            if let message = await reminders.notchSave(draft, editing: id) { problem = message; saving = false }
            else { saving = false; close() }
        }
    }
}
