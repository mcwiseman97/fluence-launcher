import AppKit
import SwiftUI

enum RemindersSettings {
    static let showUpcomingKey = "remindersShowUpcoming"

    /// Reminders due in the next 24 hours appear at the top of the launcher when it opens.
    static var showUpcoming: Bool { UserDefaults.standard.object(forKey: showUpcomingKey) as? Bool ?? true }

    /// The text after "remind me to", "add reminder", "new reminder" or "reminder", or nil for anything else.
    static func quickAddText(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 6,
              let regex = try? NSRegularExpression(pattern: #"^(?:remind me(?: to)?|add (?:a )?reminder|new reminder|reminder)[:\s]+(.{2,})$"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1 else { return nil }
        return (text as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
    }
}

extension LauncherTool {
    @MainActor static let reminders = LauncherTool(
        id: "reminders", title: "Reminders", summary: "Your Apple Reminders by list, with what is due in the next 24 hours",
        symbol: "checklist", tint: .gray,
        keywords: ["reminders", "reminder", "todo", "to do", "tasks", "task list", "due", "apple reminders"],
        screen: { dismiss in AnyView(RemindersScreen(dismiss: dismiss)) },
        options: { AnyView(RemindersOptions()) }
    )

    @MainActor static let reminderAdd = LauncherTool(
        id: "reminders-add", title: "Add Reminder", summary: "Create a reminder with a date, list, priority and more",
        symbol: "plus.circle", tint: .gray,
        keywords: ["add reminder", "new reminder", "remind me", "create reminder", "todo", "task"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(ReminderFormScreen(seed: ReminderFormSeed(), dismiss: dismiss)) }
    )
}

struct RemindersOptions: View {
    @AppStorage(RemindersSettings.showUpcomingKey) private var showUpcoming = true
    @State private var store = RemindersStore.shared

    var body: some View {
        Section {
            switch store.access {
            case .granted:
                Label("Fluence can read and change your reminders", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            case .unknown:
                HStack {
                    Label("Fluence hasn't asked for access yet", systemImage: "info.circle").foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow Access") { Task { await store.ensureAccess() } }
                        .accessibilityIdentifier("reminders-settings-allow")
                }
            case .denied:
                HStack {
                    Label("Access is off", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Spacer()
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            Toggle("Show reminders due in 24 hours at the top of the launcher", isOn: $showUpcoming)
                .accessibilityIdentifier("reminders-show-upcoming")
        } header: { Text("Reminders") } footer: {
            Text("Overdue reminders and anything due within the next 24 hours appear above your apps when you open the launcher. Type \u{201C}remind me to call Sam tomorrow 3pm\u{201D} to add one. Reminders you add here appear in the Reminders app and on your other devices through iCloud.")
        }
    }
}
