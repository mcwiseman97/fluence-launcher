import SwiftUI

/// To-dos from the Reminders app: add, complete (with undo), delete into a trash that keeps them for the days set
/// in Settings, and restore.
struct NotchTodoView: View {
    private let reminders = NotchController.shared.services.reminders
    private let trash = NotchTodoTrash.shared
    private let prefs = NotchPreferences.shared
    @State private var newTitle = ""
    @State private var due = DueChoice.none
    @State private var showingTrash = false
    @State private var completing: Set<String> = []
    @State private var undo: (id: String, title: String)?
    @State private var message: String?
    @State private var editingID: String?
    @State private var naming: Naming?
    @State private var nameText = ""

    enum Naming { case board, column }

    enum DueChoice: String, CaseIterable, Identifiable {
        case none, today, tonight, tomorrow
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: String(localized: "No Date")
            case .today: String(localized: "Today")
            case .tonight: String(localized: "Tonight")
            case .tomorrow: String(localized: "Tomorrow")
            }
        }
        var date: (Date, Bool)? {
            let calendar = Calendar.current
            switch self {
            case .none: return nil
            case .today: return (calendar.startOfDay(for: Date()), false)
            case .tonight: return (calendar.date(bySettingHour: 20, minute: 0, second: 0, of: Date()) ?? Date(), true)
            case .tomorrow: return (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date(), false)
            }
        }
    }

    var body: some View {
        switch reminders.notchAccess {
        case .granted:
            if let editingID {
                NotchTodoDetail(id: editingID, lists: reminders.notchLists) { withAnimation(.smooth) { self.editingID = nil } }
                    .transition(.opacity)
            } else {
                content
            }
        case .unknown:
            NotchEmptyState(symbol: "checklist", title: "Your to-dos from Reminders",
                            message: "Add, finish and tidy reminders right from the notch. They stay in sync with Reminders on all your devices.",
                            actionTitle: String(localized: "Allow Reminders Access")) {
                Task { _ = await reminders.notchRequestAccess() }
            }
        case .denied:
            NotchEmptyState(symbol: "checklist", title: "Reminders access is off",
                            message: "Turn on Fluence Launcher in System Settings › Privacy & Security › Reminders.",
                            actionTitle: String(localized: "Open Privacy Settings")) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
            }
        }
    }

    /// The list shown, or nil for every list.
    private var shownListID: String? {
        let chosen = prefs.data.todoListID
        return reminders.notchLists.contains { $0.id == chosen } ? chosen : nil
    }

    /// Where new to-dos go: the list shown, else Reminders' default list.
    private var listID: String {
        if boardMode, let first = board?.columns.first { return first.id }
        if let shownListID { return shownListID }
        let fallback = reminders.notchDefaultListID
        return reminders.notchLists.contains { $0.id == fallback } ? fallback : (reminders.notchLists.first?.id ?? fallback)
    }

    private var boardMode: Bool { prefs.data.todoBoardMode }

    private var boards: [NotchBoard] { NotchBoard.all(in: reminders.notchLists) }

    /// The board shown: the one chosen, else the first.
    private var board: NotchBoard? { boards.first { $0.name == prefs.data.todoBoardName } ?? boards.first }

    private var items: [ReminderItem] {
        reminders.notchItems
            .filter { shownListID == nil || $0.listID == shownListID }
            .sorted { ($0.due ?? .distantFuture, $0.priority == 0 ? 10 : $0.priority, $0.title) < ($1.due ?? .distantFuture, $1.priority == 0 ? 10 : $1.priority, $1.title) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if naming != nil {
                namingRow
            } else {
            HStack(spacing: 8) {
                if boardMode { boardMenu } else { listMenu }
                NotchTextField(prompt: boardMode ? String(localized: "Add to \(board?.columns.first.map(NotchBoard.columnTitle) ?? String(localized: "Backlog"))")
                                         : String(localized: "Add a to-do"), text: $newTitle, identifier: "notch-todo-new", onSubmit: add)
                if !boardMode {
                Menu {
                    ForEach(DueChoice.allCases) { choice in Button(choice.title) { due = choice } }
                } label: {
                    Label(due.title, systemImage: "calendar").font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("notch-todo-due")
                }
                NotchIconButton(symbol: "plus", label: String(localized: "Add To-Do"), size: 30, tint: .orange, filled: true, identifier: "notch-todo-add", action: add)
                NotchIconButton(symbol: boardMode ? "list.bullet" : "rectangle.split.3x1", label: boardMode ? String(localized: "Show List") : String(localized: "Show Board"),
                                size: 30, identifier: "notch-todo-board-toggle") {
                    withAnimation(.smooth) { prefs.data.todoBoardMode.toggle(); showingTrash = false }
                }
                NotchIconButton(symbol: showingTrash ? (boardMode ? "rectangle.split.3x1" : "list.bullet") : "trash", label: showingTrash ? String(localized: "Show To-Dos") : String(localized: "Show Trash"),
                                size: 30, identifier: "notch-todo-trash-toggle") {
                    withAnimation(.smooth) { showingTrash.toggle() }
                }
                .overlay(alignment: .topTrailing) {
                    if !trash.items.isEmpty, !showingTrash {
                        Text("\(trash.items.count)").font(.system(size: 8.5, weight: .bold)).padding(3).background(Circle().fill(.orange)).offset(x: 4, y: -4)
                    }
                }
            }
            }
            if showingTrash {
                NotchCard() { trashList }
            } else if boardMode {
                boardContent
            } else {
                NotchCard() { todoList }
            }
        }
        .overlay(alignment: .bottom) {
            if let message {
                Text(message).font(.system(size: 11.5, weight: .medium)).lineLimit(2).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(.regularMaterial)).foregroundStyle(.orange).padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("notch-todo-message")
            }
        }
        .overlay(alignment: .bottom) {
            if let undo {
                HStack(spacing: 10) {
                    Text("Completed “\(undo.title)”").font(.system(size: 11.5)).lineLimit(1)
                    Button(String(localized: "Undo")) {
                        Task { await reminders.notchSetCompleted(undo.id, false) }
                        self.undo = nil
                    }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .bold)).foregroundStyle(.orange)
                    .accessibilityIdentifier("notch-todo-undo")
                }
                .padding(.horizontal, 12).frame(height: 30)
                .background(Capsule().fill(.regularMaterial))
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task { await reminders.notchRefresh() }
    }

    // MARK: Board

    private var boardMenu: some View {
        Menu {
            ForEach(boards) { entry in
                Button { prefs.data.todoBoardName = entry.name } label: {
                    Label(entry.name, systemImage: entry.name == board?.name ? "checkmark" : "rectangle.split.3x1")
                }
            }
            if !boards.isEmpty { Divider() }
            Button { startNaming(.board) } label: { Label(String(localized: "New Board…"), systemImage: "plus") }
            if board != nil { Button { startNaming(.column) } label: { Label(String(localized: "Add Column…"), systemImage: "rectangle.badge.plus") } }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(.orange).frame(width: 8, height: 8)
                Text(board?.name ?? String(localized: "No Board")).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .frame(maxWidth: 150)
        .accessibilityIdentifier("notch-todo-board")
    }

    @ViewBuilder
    private var boardContent: some View {
        if let board {
            NotchKanbanBoard(board: board, items: reminders.notchItems, done: reminders.notchRecentlyDone, completing: completing,
                             onComplete: complete, onReopen: { item in move(item.id, to: .list(reminders.notchLists.first { $0.id == item.listID } ?? board.columns[0])) },
                             onOpen: { item in withAnimation(.smooth) { editingID = item.id } }, onRemove: remove,
                             onMove: move, onAdd: { title, list in addCard(title, to: list.id) })
        } else {
            NotchCard() {
                NotchEmptyState(symbol: "rectangle.split.3x1", title: "Make your first board",
                                message: "A board is a set of Reminders lists, one per column, so it stays in sync with your iPhone and iPad.",
                                actionTitle: String(localized: "Create Board")) { startNaming(.board) }
            }
        }
    }

    private var namingRow: some View {
        HStack(spacing: 8) {
            NotchTextField(prompt: naming == .board ? String(localized: "Name the board") : String(localized: "Name the column"),
                           text: $nameText, identifier: "notch-todo-name", onSubmit: finishNaming)
            NotchPillButton(title: String(localized: "Create"), tint: .orange, prominent: true, identifier: "notch-todo-name-create", action: finishNaming)
            NotchPillButton(title: String(localized: "Cancel"), identifier: "notch-todo-name-cancel") { withAnimation(.smooth) { naming = nil } }
        }
    }

    private func startNaming(_ kind: Naming) {
        nameText = ""
        withAnimation(.smooth) { naming = kind }
    }

    /// A board is born with Backlog and Doing; Done is not a list, it shows what was finished.
    private func finishNaming() {
        let name = NotchBoard.clean(nameText)
        guard !name.isEmpty, let kind = naming else { return }
        withAnimation(.smooth) { naming = nil }
        Task {
            switch kind {
            case .board:
                let problem = await reminders.notchCreateLists([NotchBoard.title(board: name, column: "Backlog"), NotchBoard.title(board: name, column: "Doing")],
                                                              colors: ["#8E8E93", "#FF9F0A"])
                if let problem { flash(problem) } else { prefs.data.todoBoardName = name }
            case .column:
                guard let board else { return }
                if let problem = await reminders.notchCreateLists([NotchBoard.title(board: board.name, column: name)], colors: [nil]) { flash(problem) }
            }
        }
    }

    private func move(_ id: String, to target: NotchBoard.Target) {
        Task {
            let problem: String?
            switch target {
            case .list(let list): problem = await reminders.notchMove(id, toListID: list.id, completed: false)
            case .done: problem = await reminders.notchMove(id, toListID: nil, completed: true)
            }
            if let problem { flash(problem) }
        }
    }

    private func addCard(_ title: String, to listID: String) {
        Task {
            if let problem = await reminders.notchAdd(title: title, due: nil, hasTime: false, listID: listID) { flash(problem) }
        }
    }

    private var listMenu: some View {
        Menu {
            Button { prefs.data.todoListID = "" } label: {
                Label(String(localized: "All Lists"), systemImage: shownListID == nil ? "checkmark" : "tray.full")
            }
            Divider()
            ForEach(reminders.notchLists) { list in
                Button { prefs.data.todoListID = list.id } label: {
                    Label(list.title, systemImage: list.id == shownListID ? "checkmark" : "list.bullet")
                }
            }
        } label: {
            let list = reminders.notchLists.first { $0.id == shownListID }
            HStack(spacing: 5) {
                Circle().fill(list?.color.flatMap(Color.init(notchHex:)) ?? .orange).frame(width: 8, height: 8)
                Text(list?.title ?? String(localized: "All Lists")).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .frame(maxWidth: 150)
        .accessibilityIdentifier("notch-todo-list")
    }

    @ViewBuilder
    private var todoList: some View {
        let shown = items
        if shown.isEmpty {
            Text("All done. Nothing left on this list.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { item in row(item) }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ item: ReminderItem) -> some View {
        let done = completing.contains(item.id)
        return HStack(spacing: 9) {
            Button { complete(item) } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(done ? .orange : .primary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Complete \(item.title)"))
            .accessibilityIdentifier("notch-todo-complete-" + item.title)
            Button { withAnimation(.smooth) { editingID = item.id } } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if item.priority > 0 { Text(String(repeating: "!", count: item.priority < 5 ? 3 : item.priority == 5 ? 2 : 1)).foregroundStyle(.orange) }
                    Text(item.title).strikethrough(done).lineLimit(1)
                }
                .font(.system(size: 12.5))
                let detail = [item.dueText, shownListID == nil ? item.listTitle : nil].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(item.isOverdue ? .red : .primary.opacity(0.5)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("notch-todo-open-" + item.title)
            HStack(spacing: 5) {
                if !item.notes.isEmpty { Image(systemName: "note.text") }
                if item.url != nil { Image(systemName: "link") }
                if !item.alerts.isEmpty { Image(systemName: "bell") }
                if item.repeatSummary != nil { Image(systemName: "repeat") }
            }
            .font(.system(size: 10)).foregroundStyle(.primary.opacity(0.4))
            Spacer(minLength: 4)
            Button { remove(item) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(.primary.opacity(0.4))
                .help(String(localized: "Move to Trash"))
                .accessibilityLabel(String(localized: "Delete \(item.title)"))
                .accessibilityIdentifier("notch-todo-delete-" + item.title)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .opacity(done ? 0.5 : 1)
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }

    @ViewBuilder
    private var trashList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Kept for \(prefs.data.todoTrashDays) days").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.5))
                Spacer()
                if !trash.items.isEmpty {
                    Button(String(localized: "Empty Trash"), role: .destructive) { trash.empty() }
                        .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.red)
                        .accessibilityIdentifier("notch-todo-empty-trash")
                }
            }
            .padding(.horizontal, 6)
            if trash.items.isEmpty {
                Text("Trash is empty.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(trash.items) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.35))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).font(.system(size: 12.5)).lineLimit(1)
                                    Text("\(item.listTitle) · deleted \(item.deletedAt.formatted(.relative(presentation: .named)))")
                                        .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.45)).lineLimit(1)
                                }
                                Spacer()
                                NotchPillButton(title: String(localized: "Restore"), symbol: "arrow.uturn.backward", tint: .orange, identifier: "notch-todo-restore-" + item.title) {
                                    restore(item)
                                }
                                Button { trash.remove(item.id) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                                    .buttonStyle(.plain).foregroundStyle(.primary.opacity(0.4))
                                    .accessibilityLabel(String(localized: "Delete Forever"))
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    // MARK: Actions

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        newTitle = ""
        message = nil
        let dueDate = due.date
        Task {
            if let problem = await reminders.notchAdd(title: title, due: dueDate?.0, hasTime: dueDate?.1 ?? false, listID: listID) {
                // Keep what was typed so a failed save is never silently lost, and say why.
                if newTitle.isEmpty { newTitle = title }
                flash(problem)
            }
        }
    }

    /// Shows a problem over the list for a few seconds.
    private func flash(_ text: String) {
        withAnimation(.smooth) { message = text }
        Task {
            try? await Task.sleep(for: .seconds(6))
            if message == text { withAnimation(.smooth) { message = nil } }
        }
    }

    private func complete(_ item: ReminderItem) {
        withAnimation(.spring(response: 0.3)) { _ = completing.insert(item.id) }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            await reminders.notchSetCompleted(item.id, true)
            completing.remove(item.id)
            withAnimation(.spring) { undo = (item.id, item.title) }
            try? await Task.sleep(for: .seconds(5))
            if undo?.id == item.id { withAnimation { undo = nil } }
        }
    }

    private func remove(_ item: ReminderItem) {
        Task {
            if let snapshot = await reminders.notchDelete(item.id) { trash.add(snapshot) }
        }
    }

    private func restore(_ item: NotchTrashedReminder) {
        Task {
            if let problem = await reminders.notchRestore(item) { flash(problem) } else { trash.remove(item.id) }
        }
    }
}
