import SwiftUI

struct RadialSettings: View {
    @AppStorage(RadialModel.enabledKey) private var enabled = true
    @AppStorage(RadialModel.triggerKey) private var fourFinger = true
    @AppStorage(RadialModel.fingerCountKey) private var fingerCount = 4
    @State private var model = RadialModel.shared
    @State private var ring = RadialModel.Ring.inner
    @State private var trusted = AXIsProcessTrusted()

    private var ids: [String] { model.ids(ring) }
    private var actions: [RadialAction] { model.resolved(ids) }

    var body: some View {
        Form {
            Section {
                Toggle("Enable the radial menu", isOn: $enabled)
                    .accessibilityIdentifier("radial-enable")
                Toggle("Open it with a multi-finger click on the trackpad", isOn: $fourFinger)
                    .disabled(!enabled)
                    .accessibilityIdentifier("radial-trigger")
                Picker("Fingers", selection: $fingerCount) {
                    Text("Three").tag(3)
                    Text("Four").tag(4)
                }
                .pickerStyle(.segmented)
                .disabled(!enabled || !fourFinger)
                .accessibilityIdentifier("radial-fingers-choice")
                LabeledContent("Mouse button") {
                    HStack(spacing: 8) {
                        if model.learningMouseButton {
                            Text("Press the button you want…").foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelLearning() }
                        } else {
                            Text(model.mouseButton.map { "Button \($0 + 1)" } ?? "Not set")
                                .foregroundStyle(model.mouseButton == nil ? Color.secondary : Color.primary)
                                .accessibilityIdentifier("radial-mouse-button")
                            Button(model.mouseButton == nil ? "Set…" : "Change…") {
                                model.learnMouseButton()
                                RadialMenuController.shared.sync()
                            }
                            .accessibilityIdentifier("radial-mouse-learn")
                            if model.mouseButton != nil {
                                Button("Clear") { model.mouseButton = nil; RadialMenuController.shared.sync() }
                                    .accessibilityIdentifier("radial-mouse-clear")
                            }
                        }
                    }
                }
                .disabled(!enabled)
                HStack {
                    Button("Show It Now") { RadialMenuController.shared.open(at: NSEvent.mouseLocation) }
                        .disabled(!enabled)
                        .accessibilityIdentifier("radial-show")
                    Spacer()
                }
            } header: {
                Text("Radial Menu")
            } footer: {
                Text("Click with three or four fingers (your choice above), or press your chosen mouse button, to open the ring where the pointer is. Move onto a slice and let go, or click it, to run it. The mouse button toggles it: press again, Esc, or click the hub to close. For an MX Master, use the thumb button; if nothing registers, assign it in Logi Options+ to a plain button such as Middle Click or Button 6 first.")
            }

            Section {
                LabeledContent("Trackpad") {
                    Text(TrackpadTouches.shared.deviceCount > 0 ? "Detected" : "Not detected yet")
                        .foregroundStyle(TrackpadTouches.shared.deviceCount > 0 ? Color.green : Color.secondary)
                }
                LabeledContent("Fingers on the trackpad") {
                    // Put your fingers down to check they are counted; the menu opens on a click with the chosen number.
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text("\(TrackpadTouches.shared.fingers)").monospacedDigit()
                            .accessibilityIdentifier("radial-fingers")
                    }
                }
                LabeledContent("Accessibility") {
                    if trusted {
                        Text("Allowed").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                        }
                    }
                }
            } header: {
                Text("Status")
            } footer: {
                Text(trusted
                     ? "The opening click is swallowed, so it doesn't also land on what is under the pointer."
                     : "Without Accessibility the menu still opens, but the click also reaches the app under the pointer.")
            }

            Section {
                Picker("Ring", selection: $ring) {
                    ForEach(RadialModel.Ring.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("radial-ring")

                HStack(alignment: .top, spacing: 18) {
                    RadialMenuView(inner: model.resolved(model.inner), outer: model.resolved(model.outer), size: 230)
                        .padding(.vertical, 6)
                    VStack(spacing: 4) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { position, action in
                            row(action, position: position)
                        }
                        HStack {
                            Menu("Add Segment") {
                                let existing = Set(ids)
                                let groups = Dictionary(grouping: model.catalog.filter { !existing.contains($0.id) }, by: \.group)
                                ForEach(groups.keys.sorted(), id: \.self) { group in
                                    Menu(group) {
                                        ForEach(groups[group] ?? []) { item in
                                            Button { model.add(item.id, to: ring) } label: { Label(item.title, systemImage: item.symbol) }
                                        }
                                    }
                                }
                            }
                            .disabled(ids.count >= RadialModel.allowed.upperBound)
                            .fixedSize()
                            .accessibilityIdentifier("radial-add")
                            Spacer()
                            Button("Reset Ring") { model.reset(ring) }
                                .accessibilityIdentifier("radial-reset")
                        }
                        .padding(.top, 6)
                    }
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("Each ring holds \(RadialModel.allowed.lowerBound) to \(RadialModel.allowed.upperBound) slices, starting at the top and going clockwise.")
            }
        }
        .formStyle(.grouped)
        .onAppear { trusted = AXIsProcessTrusted() }
    }

    private func row(_ action: RadialAction, position: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(action.title).lineLimit(1)
            Spacer(minLength: 6)
            Button { model.move(action.id, in: ring, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(position == 0)
                .accessibilityLabel("Move \(action.title) earlier")
            Button { model.move(action.id, in: ring, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(position == actions.count - 1)
                .accessibilityLabel("Move \(action.title) later")
            Button { model.remove(action.id, from: ring) } label: { Image(systemName: "trash") }
                .disabled(ids.count <= RadialModel.allowed.lowerBound)
                .accessibilityLabel("Remove \(action.title)")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3).padding(.horizontal, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("radial-row-\(ring == .inner ? 0 : 1)-\(position)")
    }
}

extension SettingsPane {
    @MainActor static let radial = SettingsPane(
        id: "radial", title: "Radial Menu", symbol: "circle.hexagongrid.fill", tint: .pink,
        group: "Launcher", subtitle: "A ring of actions at the pointer, opened with a three- or four-finger click.",
        content: { AnyView(RadialSettings()) }
    )
}
