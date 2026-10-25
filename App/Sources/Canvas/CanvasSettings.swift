import AppKit
import SwiftUI

/// The tool's page in Settings.
struct CanvasOptions: View {
    @State private var store = CanvasStore.shared
    @State private var host = CanvasConfig.host
    @State private var newToken = ""
    @State private var message: String?
    @State private var working = false
    @State private var calendarStatus: String?
    @AppStorage(CanvasStore.Key.notifyDeadlines) private var notifyDeadlines = true
    @AppStorage(CanvasStore.Key.deadlineHours) private var deadlineHours = "24, 2"
    @AppStorage(CanvasStore.Key.notifyGrades) private var notifyGrades = true
    @AppStorage(CanvasStore.Key.notifyAnnouncements) private var notifyAnnouncements = true
    @AppStorage(CanvasStore.Key.notifyMissing) private var notifyMissing = true
    @AppStorage(CanvasStore.Key.notifyInbox) private var notifyInbox = false
    @AppStorage(CanvasStore.Key.showPastTerms) private var showPast = false
    @AppStorage(CanvasStore.Key.background) private var background = false
    @AppStorage(CanvasStore.Key.backgroundMinutes) private var minutes = 30
    @AppStorage(CanvasStore.Key.calendarSync) private var calendarSync = false
    @AppStorage(CanvasStore.Key.writeComplete) private var writeComplete = false
    @AppStorage(CanvasStore.Key.writeReply) private var writeReply = false
    @AppStorage(CanvasStore.Key.writeSubmit) private var writeSubmit = false

    var body: some View {
        Section {
            LabeledContent("School") {
                TextField("school.instructure.com", text: $host).textFieldStyle(.roundedBorder).frame(width: 260)
                    .onSubmit { applyHost() }.accessibilityIdentifier("canvas-setting-host")
            }
            LabeledContent("Access token") {
                HStack {
                    Image(systemName: statusSymbol).foregroundStyle(statusColor)
                    Text(tokenStatus).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("canvas-setting-status")
            }
            LabeledContent(store.isConfigured ? "Replace token" : "Paste token") {
                HStack {
                    SecureField("Canvas access token", text: $newToken).textFieldStyle(.roundedBorder).frame(width: 240).accessibilityIdentifier("canvas-setting-token")
                    Button(working ? "Checking…" : "Save & Test") { save() }.disabled(working || newToken.isEmpty).accessibilityIdentifier("canvas-setting-save")
                }
            }
            HStack {
                Button("Open Canvas Token Page") { applyHost(); NSWorkspace.shared.open(CanvasConfig.tokenSettingsURL) }
                Button("Test Connection") { test() }.disabled(!store.isConfigured || working).accessibilityIdentifier("canvas-setting-test")
                Button("Disconnect…", role: .destructive) { store.disconnect() }.disabled(!store.isConfigured)
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        } header: { Text("Connection") } footer: {
            Text("The token is stored only in your Mac's Keychain (this Mac only) and is sent only to \(CanvasConfig.host) over HTTPS. Some schools issue short-lived tokens; when Canvas rejects yours, Fluence pauses and asks for a new one.")
        }

        if !store.courses.isEmpty {
            Section {
                ForEach(store.courses) { course in
                    Toggle(course.title, isOn: Binding(get: { !store.hiddenCourseIDs.contains(course.id.value) }, set: { store.setCourse(course.id.value, visible: $0) }))
                }
                Toggle("Include classes from ended terms", isOn: $showPast)
            } header: { Text("Classes to show") }
        }

        Section {
            Toggle("Remind me before things are due", isOn: $notifyDeadlines).onChange(of: notifyDeadlines) { CanvasNotifier.scheduleDeadlines(for: store) }
            if notifyDeadlines {
                LabeledContent("Hours before") {
                    TextField("24, 2", text: $deadlineHours).textFieldStyle(.roundedBorder).frame(width: 120)
                        .onSubmit { CanvasNotifier.scheduleDeadlines(for: store) }
                }
            }
            Toggle("New grades", isOn: $notifyGrades)
            Toggle("New announcements, assignments and moved due dates", isOn: $notifyAnnouncements)
            Toggle("Newly missing work", isOn: $notifyMissing)
            Toggle("New inbox messages", isOn: $notifyInbox)
        } header: { Text("Notifications") } footer: {
            Text("Deadline reminders are scheduled with macOS and fire on their own. The others appear after a refresh notices a change.")
        }

        Section {
            Toggle("Refresh in the background", isOn: $background).onChange(of: background) { store.applyBackgroundSetting() }
            if background {
                Picker("Every", selection: $minutes) {
                    Text("15 minutes").tag(15); Text("30 minutes").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120)
                }
                .onChange(of: minutes) { store.applyBackgroundSetting() }
            }
            Toggle("Copy due dates to a “Canvas” calendar in the Calendar app", isOn: $calendarSync)
                .onChange(of: calendarSync) { if calendarSync { Task { calendarStatus = await CanvasCalendarSync.shared.syncNow(store: store) } } }
            if let calendarStatus { Text(calendarStatus).font(.callout).foregroundStyle(.secondary) }
        } header: { Text("Updating") } footer: {
            Text("Off by default: Fluence refreshes when you open Canvas (showing what it saved first) and when you press refresh, so nothing runs while you aren't using it.")
        }

        Section {
            Toggle("Mark assignments as done in my Canvas to-do list", isOn: $writeComplete)
            Toggle("Reply to messages", isOn: $writeReply)
            Toggle("Submit text or link assignments", isOn: $writeSubmit)
        } header: { Text("Actions that change things in Canvas") } footer: {
            Text("All off by default. Each action asks you to confirm first. Everything else in this tool only reads.")
        }
    }

    private var tokenStatus: String {
        switch store.connection {
        case .notConfigured: "None saved"
        case .expired: "Expired or rejected"
        case .connecting: "Checking…"
        case .connected: store.lastRefresh == nil ? "Saved" : "Working · " + store.statusLine
        case .offline: "Saved (offline)"
        case .failed(let why): why
        }
    }
    private var statusSymbol: String {
        switch store.connection { case .connected: "checkmark.circle.fill"; case .expired: "key.slash"; case .notConfigured: "minus.circle"; default: "exclamationmark.circle" }
    }
    private var statusColor: Color {
        switch store.connection { case .connected: .green; case .expired: .orange; default: .secondary }
    }

    private func applyHost() {
        if let normalized = CanvasConfig.normalize(host) { CanvasConfig.host = normalized; host = normalized }
        else { host = CanvasConfig.host; message = "That isn't a valid Canvas address." }
    }

    private func save() {
        applyHost()
        working = true; message = nil
        let token = newToken
        Task {
            let error = await store.connect(token: token)
            working = false
            message = error ?? "Connected."
            if error == nil { newToken = "" }
        }
    }

    private func test() {
        working = true; message = nil
        Task {
            do {
                if store.connection == .expired { await CanvasClient.shared.setSuspended(false) }
                let result = try await CanvasClient.shared.raw("/api/v1/users/self/profile")
                message = "Canvas answered \(result.status)" + (result.remaining.map { " · rate budget left \(Int($0))" } ?? "") + "."
                if store.connection == .expired { store.resumeAfterTest() }
            } catch {
                if let c = error as? CanvasError { store.handle(c); message = c.errorDescription } else { message = error.localizedDescription }
            }
            working = false
        }
    }
}

