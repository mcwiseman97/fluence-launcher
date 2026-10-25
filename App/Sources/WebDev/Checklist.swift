import SwiftUI

struct WDTask: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var done = false
    var note = ""
}

struct WDWeek: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var tasks: [WDTask]
    var progress: Double { tasks.isEmpty ? 0 : Double(tasks.filter(\.done).count) / Double(tasks.count) }
}

@MainActor
@Observable
final class WDChecklistModel {
    static let shared = WDChecklistModel()
    private struct Saved: Codable { var weeks: [WDWeek]; var selected: UUID? }
    private let file = WDJSONFile<Saved>(name: "checklist.json", fallback: Saved(weeks: [], selected: nil))
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    static let defaultTasks = ["Read the week's materials", "Complete the learning activities", "Join the team activity", "Update the development document", "Submit the assignment"]

    var weeks: [WDWeek] { didSet { scheduleSave() } }
    var selectedID: UUID? { didSet { scheduleSave() } }

    init() {
        let saved = file.load()
        if saved.weeks.isEmpty {
            weeks = (1...7).map { WDWeek(title: "Week \($0)", tasks: Self.defaultTasks.map { WDTask(title: $0) }) }
            selectedID = weeks.first?.id
        } else {
            weeks = saved.weeks
            selectedID = saved.selected ?? saved.weeks.first?.id
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weeks, selectedID, file] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { file.save(Saved(weeks: weeks, selected: selectedID)) }
        }
    }

    var selectedIndex: Int? { weeks.firstIndex { $0.id == selectedID } }
    var overall: Double {
        let all = weeks.flatMap(\.tasks)
        return all.isEmpty ? 0 : Double(all.filter(\.done).count) / Double(all.count)
    }

    func addWeek() {
        let week = WDWeek(title: "Week \(weeks.count + 1)", tasks: Self.defaultTasks.map { WDTask(title: $0) })
        weeks.append(week)
        selectedID = week.id
    }

    func markdown(_ week: WDWeek) -> String {
        "## \(week.title)\n\n" + week.tasks.map { "- [\($0.done ? "x" : " ")] \($0.title)" + ($0.note.wdTrimmed.isEmpty ? "" : " (\($0.note.wdTrimmed))") }.joined(separator: "\n") + "\n"
    }
}

struct WDChecklistScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDChecklistModel.shared
    @State private var newTask = ""

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Course Checklist", subtitle: "\(Int(model.overall * 100))% of everything done") {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 6) {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.weeks) { week in
                                Button { model.selectedID = week.id } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(week.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text("\(week.tasks.filter(\.done).count)/\(week.tasks.count)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                                        }
                                        ProgressView(value: week.progress).tint(week.progress >= 1 ? WDStyle.good : WDStyle.accent)
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(model.selectedID == week.id ? WDStyle.accent.opacity(0.2) : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("check-week-" + week.title)
                            }
                        }
                        .padding(2)
                    }
                    .scrollIndicators(.never)
                    WDButton(title: "Add week", symbol: "plus", id: "check-add-week") { model.addWeek() }
                }
                .padding(6)
                .frame(width: 200)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                if let i = model.selectedIndex { weekView(i) } else { WDEmpty(symbol: "checklist", title: "No week selected", message: "Add a week to start tracking.") }
            }
        }
    }

    private func weekView(_ i: Int) -> some View {
        @Bindable var model = model
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("Week name", text: $model.weeks[i].title).textFieldStyle(.plain).font(.system(size: 15, weight: .bold))
                Spacer()
                WDButton(title: "Copy as Markdown", symbol: "doc.on.doc", id: "check-copy") { wdCopy(model.markdown(model.weeks[i]), navigation, message: "Checklist copied") }
                WDIconButton(symbol: "arrow.counterclockwise", label: "Uncheck All") { for t in model.weeks[i].tasks.indices { model.weeks[i].tasks[t].done = false } }
                WDIconButton(symbol: "trash", label: "Delete Week", tint: WDStyle.danger) { confirmDelete(i) }
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach($model.weeks[i].tasks) { $task in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Button { task.done.toggle() } label: {
                                    Image(systemName: task.done ? "checkmark.circle.fill" : "circle").font(.system(size: 16)).foregroundStyle(task.done ? WDStyle.good : WDStyle.tertiary)
                                }
                                .buttonStyle(.plain).accessibilityLabel(task.done ? "Mark not done" : "Mark done").accessibilityIdentifier("check-task-toggle")
                                TextField("Task", text: $task.title).textFieldStyle(.plain).font(.system(size: 13)).strikethrough(task.done).foregroundStyle(task.done ? WDStyle.secondary : Color.primary)
                                Button { model.weeks[i].tasks.removeAll { $0.id == task.id } } label: { Image(systemName: "minus.circle").foregroundStyle(WDStyle.tertiary) }.buttonStyle(.plain).accessibilityLabel("Remove task")
                            }
                            TextField("Note (link, grade, reminder)", text: $task.note).textFieldStyle(.plain).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).padding(.leading, 26)
                        }
                        .padding(8).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    HStack(spacing: 6) {
                        WDField(prompt: "Add a task", text: $newTask, identifier: "check-new-task").onSubmit { addTask(i) }
                        WDButton(title: "Add", symbol: "plus", id: "check-add-task") { addTask(i) }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func addTask(_ i: Int) {
        let t = newTask.wdTrimmed
        guard !t.isEmpty else { return }
        model.weeks[i].tasks.append(WDTask(title: t))
        newTask = ""
    }

    private func confirmDelete(_ i: Int) {
        let week = model.weeks[i]
        navigation.confirmation = PendingConfirmation(title: "Delete “\(week.title)”?", message: "Its tasks and notes are removed.", confirmTitle: "Delete") {
            model.weeks.removeAll { $0.id == week.id }
            model.selectedID = model.weeks.first?.id
        }
    }
}
