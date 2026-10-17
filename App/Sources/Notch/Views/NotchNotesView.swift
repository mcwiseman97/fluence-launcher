import SwiftUI

/// A scratchpad that saves as you type, straight into Fluence's Quick Notes, with the recent notes beside it.
struct NotchNotesView: View {
    private static let currentKey = "notchScratchNoteID"
    private let notes = NotchController.shared.services.notes
    @State private var text = ""
    @State private var currentID: UUID?
    @State private var recent: [(id: UUID, title: String, updated: Date)] = []
    @State private var saveTask: Task<Void, Never>?
    @State private var copied = false
    @State private var focusRequest = 0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            NotchCard(tint: .yellow) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NotchHeading("Scratchpad")
                        if currentID != nil {
                            Text("Saved to Quick Notes").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.45))
                        }
                    }
                    ZStack(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Jot something down…").font(.system(size: 13)).foregroundStyle(.primary.opacity(0.3)).padding(.top, 2).padding(.leading, 7)
                                .allowsHitTesting(false)
                        }
                        NotchMarkdownEditor(text: $text, focusRequest: focusRequest) { focused in
                            NotchController.shared.isEditing = focused
                        }
                    }
                    HStack(spacing: 6) {
                        NotchPillButton(title: String(localized: "New"), symbol: "square.and.pencil", tint: .yellow, identifier: "notch-notes-new") { startNew() }
                        NotchPillButton(title: copied ? String(localized: "Copied") : String(localized: "Copy"), symbol: copied ? "checkmark" : "doc.on.doc",
                                        tint: .primary, identifier: "notch-notes-copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                        }
                        .disabled(text.isEmpty)
                        Spacer()
                        if let currentID {
                            NotchPillButton(title: String(localized: "Open in Quick Notes"), symbol: "arrow.up.forward", tint: .primary, identifier: "notch-notes-open") {
                                flush()
                                notes.notchOpenInLauncher(currentID)
                            }
                        }
                    }
                }
            }
            NotchCard() {
                VStack(alignment: .leading, spacing: 4) {
                    NotchHeading("Recent")
                    if recent.isEmpty {
                        Text("Notes you write show here.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                    }
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(recent, id: \.id) { note in
                                Button { load(note.id) } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(note.title).font(.system(size: 12, weight: note.id == currentID ? .semibold : .regular)).lineLimit(1)
                                        Text(note.updated, format: .relative(presentation: .named)).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.45))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(note.id == currentID ? Color.yellow.opacity(0.15) : .clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(NotchRowStyle())
                                .accessibilityLabel(note.title)
                                .accessibilityIdentifier("notch-note-" + note.title)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
            .frame(width: 200)
        }
        .onAppear(perform: restore)
        .onDisappear(perform: flush)
        .onChange(of: text) { _, _ in scheduleSave() }
    }

    private func restore() {
        let saved = UserDefaults.standard.string(forKey: Self.currentKey).flatMap(UUID.init(uuidString:))
        if let saved, let body = notes.notchText(of: saved) {
            currentID = saved
            text = body
        } else {
            currentID = nil
            text = ""
        }
        recent = notes.notchRecentNotes(limit: 12)
    }

    private func load(_ id: UUID) {
        flush()
        guard let body = notes.notchText(of: id) else { return }
        currentID = id
        text = body
        UserDefaults.standard.set(id.uuidString, forKey: Self.currentKey)
    }

    private func startNew() {
        flush()
        currentID = nil
        text = ""
        UserDefaults.standard.removeObject(forKey: Self.currentKey)
        focusRequest += 1
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    /// Writes the scratchpad to its note now, creating the note on the first words.
    private func flush() {
        saveTask?.cancel()
        let body = text
        if let currentID {
            if notes.notchText(of: currentID) != body { notes.notchUpdate(currentID, text: body) }
        } else if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let id = notes.notchCreate(body) {
            currentID = id
            UserDefaults.standard.set(id.uuidString, forKey: Self.currentKey)
        }
        recent = notes.notchRecentNotes(limit: 12)
    }
}
