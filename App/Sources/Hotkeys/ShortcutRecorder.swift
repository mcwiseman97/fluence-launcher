import AppKit
import FluenceTools
import SwiftUI

/// The one control for choosing a keyboard shortcut, used for the launcher's own shortcut and every
/// tool's. Click it, press the combination; Escape cancels and ⌫ clears. Conflicts are explained
/// and nothing is saved until the shortcut is free.
struct ShortcutRecorder: View {
    let id: String
    @State private var store = ShortcutStore.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    private var isLauncher: Bool { id == ShortcutStore.launcherID }
    private var current: Shortcut? { store.shortcut(for: id) }
    private var isCustom: Bool { store.map.bindings[id] != nil }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    Text(recording ? "Type shortcut…" : (current?.display ?? "Record Shortcut"))
                        .frame(minWidth: 110)
                }
                .buttonStyle(.bordered)
                .tint(recording ? .accentColor : nil)
                .accessibilityLabel("Shortcut")
                .accessibilityValue(recording ? "recording" : (current?.display ?? "none"))
                .accessibilityIdentifier("recorder-" + id)

                if isCustom {
                    Button {
                        store.set(nil, for: id)
                        message = nil
                    } label: {
                        Image(systemName: isLauncher ? "arrow.uturn.backward.circle" : "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(isLauncher ? "Back to ⌥Space" : "Remove shortcut")
                    .accessibilityLabel(isLauncher ? "Reset shortcut" : "Clear shortcut")
                    .accessibilityIdentifier("recorder-clear-" + id)
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("recorder-message-" + id)
            } else if let failure = store.failures[id] {
                Text(failure).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("recorder-failure-" + id)
            }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        message = nil
        recording = true
        store.isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        store.isRecording = false
    }

    /// Returns true when the key was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Shortcut.Modifier = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        if modifiers.isEmpty && event.keyCode == 53 {          // Escape
            stop()
            return true
        }
        if modifiers.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {   // Delete
            store.set(nil, for: id)
            message = nil
            stop()
            return true
        }
        let shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        if let issue = store.set(shortcut, for: id) {
            message = issue.message
        } else {
            message = nil
        }
        stop()
        return true
    }
}
