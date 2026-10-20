import SwiftUI

/// A Kanban board kept in Reminders: lists named "Board · <board> · <column>", one list per column, then a Done column
/// that shows what was finished in the last week. Nothing is stored outside Reminders, so the board is the same on every device.
struct NotchBoard: Identifiable, Hashable {
    let name: String
    let columns: [ReminderList]
    var id: String { name }

    enum Target { case list(ReminderList), done }

    static let prefix = "Board"
    static let separator = " · "

    static func title(board: String, column: String) -> String { [prefix, board, column].joined(separator: separator) }

    /// A name that survives being put in a list title.
    static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: separator, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parts(of list: ReminderList) -> (board: String, column: String)? {
        let parts = list.title.components(separatedBy: separator)
        guard parts.count == 3, parts[0] == prefix, !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return (parts[1], parts[2])
    }

    static func columnTitle(_ list: ReminderList) -> String { parts(of: list)?.column ?? list.title }

    /// Common column names keep their natural order; any other name goes after them, alphabetically.
    private static let known = ["backlog", "to do", "todo", "next", "ready", "doing", "in progress", "review", "testing", "blocked"]

    static func all(in lists: [ReminderList]) -> [NotchBoard] {
        var grouped: [String: [ReminderList]] = [:]
        for list in lists { if let p = parts(of: list) { grouped[p.board, default: []].append(list) } }
        func rank(_ list: ReminderList) -> Int { known.firstIndex(of: columnTitle(list).lowercased()) ?? known.count }
        return grouped
            .map { NotchBoard(name: $0.key, columns: $0.value.sorted { (rank($0), columnTitle($0)) < (rank($1), columnTitle($1)) }) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct NotchKanbanBoard: View {
    let board: NotchBoard
    let items: [ReminderItem]
    let done: [ReminderItem]
    let completing: Set<String>
    let onComplete: (ReminderItem) -> Void
    let onReopen: (ReminderItem) -> Void
    let onOpen: (ReminderItem) -> Void
    let onRemove: (ReminderItem) -> Void
    let onMove: (String, NotchBoard.Target) -> Void
    let onAdd: (String, ReminderList) -> Void

    var body: some View {
        GeometryReader { geo in
            let count = board.columns.count + 1
            let gap = NotchLayout.gap
            // Up to three columns share the width; more scroll sideways, three showing at a time.
            let shown = CGFloat(min(count, 3))
            let width = (geo.size.width - gap * (shown - 1)) / shown
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(Array(board.columns.enumerated()), id: \.element.id) { index, list in
                        let cards = items.filter { $0.listID == list.id }
                        NotchKanbanColumn(title: NotchBoard.columnTitle(list), tint: list.color.flatMap(Color.init(notchHex:)) ?? .gray,
                                          items: cards, completing: completing, isDone: false,
                                          left: index > 0 ? board.columns[index - 1] : nil,
                                          right: .some(index + 1 < board.columns.count ? .list(board.columns[index + 1]) : .done),
                                          onComplete: onComplete, onReopen: onReopen, onOpen: onOpen, onRemove: onRemove,
                                          onMove: { id, target in onMove(id, target) }, onDrop: { id in onMove(id, .list(list)) },
                                          onAdd: { onAdd($0, list) })
                            .frame(width: width)
                    }
                    NotchKanbanColumn(title: String(localized: "Done"), tint: .green, items: done.filter { item in board.columns.contains { $0.id == item.listID } },
                                      completing: [], isDone: true, left: board.columns.last, right: nil,
                                      onComplete: onComplete, onReopen: onReopen, onOpen: onOpen, onRemove: onRemove,
                                      onMove: { id, target in onMove(id, target) }, onDrop: { id in onMove(id, .done) }, onAdd: { _ in })
                        .frame(width: width)
                }
                .frame(height: geo.size.height)
            }
            .scrollIndicators(.never)
        }
    }
}

private struct NotchKanbanColumn: View {
    let title: String
    let tint: Color
    let items: [ReminderItem]
    let completing: Set<String>
    let isDone: Bool
    /// The column a card moves to with ◀, and the one it moves to with ▶ (nil where there is none).
    let left: ReminderList?
    let right: NotchBoard.Target?
    let onComplete: (ReminderItem) -> Void
    let onReopen: (ReminderItem) -> Void
    let onOpen: (ReminderItem) -> Void
    let onRemove: (ReminderItem) -> Void
    let onMove: (String, NotchBoard.Target) -> Void
    let onDrop: (String) -> Void
    let onAdd: (String) -> Void

    @State private var targeted = false
    @State private var adding = false
    @State private var newTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(title).font(.system(size: 10, weight: .semibold)).textCase(.uppercase).tracking(0.6).foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                Spacer(minLength: 2)
                Text("\(items.count)").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.primary.opacity(0.4))
                if !isDone {
                    Button { withAnimation(.smooth) { adding.toggle() } } label: { Image(systemName: "plus").font(.system(size: 9.5, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.primary.opacity(0.5))
                        .accessibilityLabel(String(localized: "Add to \(title)"))
                        .accessibilityIdentifier("notch-kanban-plus-" + title)
                }
            }
            .padding(.horizontal, 4)
            if adding {
                NotchTextField(prompt: String(localized: "New card"), text: $newTitle, identifier: "notch-kanban-new-" + title) {
                    let text = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    newTitle = ""
                    withAnimation(.smooth) { adding = false }
                    if !text.isEmpty { onAdd(text) }
                }
            }
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(items) { item in
                        NotchKanbanCard(item: item, finishing: completing.contains(item.id), isDone: isDone,
                                        onComplete: { onComplete(item) }, onReopen: { onReopen(item) }, onOpen: { onOpen(item) }, onRemove: { onRemove(item) },
                                        moveLeft: left.map { list in { onMove(item.id, .list(list)) } },
                                        moveRight: right.map { target in { onMove(item.id, target) } })
                    }
                }
            }
            .scrollIndicators(.never)
            if items.isEmpty && !adding {
                Text(isDone ? "Finished cards show here." : "Drop a card here.").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.35))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: NotchLayout.cardRadius, style: .continuous)
                .fill(targeted ? tint.opacity(0.18) : Color.primary.opacity(0.055))
                .overlay(RoundedRectangle(cornerRadius: NotchLayout.cardRadius, style: .continuous)
                    .strokeBorder(targeted ? tint.opacity(0.7) : Color.primary.opacity(0.07), lineWidth: 1))
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            onDrop(id)
            return true
        } isTargeted: { targeted = $0 }
        .animation(.smooth(duration: 0.18), value: targeted)
    }
}

private struct NotchKanbanCard: View {
    let item: ReminderItem
    let finishing: Bool
    let isDone: Bool
    let onComplete: () -> Void
    let onReopen: () -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void
    let moveLeft: (() -> Void)?
    let moveRight: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        let checked = finishing || isDone
        HStack(alignment: .top, spacing: 7) {
            Button { isDone ? onReopen() : onComplete() } label: {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle").font(.system(size: 14))
                    .foregroundStyle(checked ? Color.green : .primary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isDone ? String(localized: "Reopen \(item.title)") : String(localized: "Complete \(item.title)"))
            .accessibilityIdentifier("notch-kanban-check-" + item.title)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if item.priority > 0, !isDone {
                            Text(String(repeating: "!", count: item.priority < 5 ? 3 : item.priority == 5 ? 2 : 1)).foregroundStyle(.orange)
                        }
                        Text(item.title).strikethrough(checked).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(checked ? 0.5 : 1))
                    if !isDone, let due = item.dueText {
                        Text(due).font(.system(size: 9.5)).foregroundStyle(item.isOverdue ? .red : .primary.opacity(0.5)).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDone)
            .accessibilityIdentifier("notch-kanban-open-" + item.title)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(hovering ? 0.11 : 0.07)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                HStack(spacing: 2) {
                    if let moveLeft { arrow("chevron.left", String(localized: "Move Left"), moveLeft) }
                    if let moveRight { arrow("chevron.right", String(localized: "Move Right"), moveRight) }
                }
                .padding(4)
                .transition(.opacity)
            }
        }
        .opacity(finishing ? 0.5 : 1)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .draggable(item.id)
        .contextMenu {
            if !isDone { Button(String(localized: "Open")) { onOpen() } }
            Button(String(localized: "Move to Trash"), role: .destructive) { onRemove() }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)).frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("notch-kanban-" + (symbol == "chevron.left" ? "left-" : "right-") + item.title)
    }
}
