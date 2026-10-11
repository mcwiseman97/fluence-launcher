import AppKit
import SwiftUI

/// The menu bar panel's Cleaner page: scan, review what was found, move it to the Trash.
struct CleanerTab: View {
    @State private var model = CleanerModel.shared

    var body: some View {
        Group {
            switch model.stage {
            case .idle: idle
            case .scanning: scanning
            case .review: review
            case .confirming: confirm
            case .working: scanning
            case .done: done
            }
        }
        .onAppear { model.syncSchedule() }
    }

    // MARK: Start

    private var idle: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("Clean up your Mac").font(.system(size: 18, weight: .semibold))
                    Text("Scans for leftovers from uninstalled apps, caches, logs, old screenshots and the Trash. You review everything first, and removed items go to the Trash.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button { model.startScan() } label: {
                        Text("Scan").font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 26).padding(.vertical, 9)
                            .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cleaner-scan")
                }
                .padding(.top, 16)

                VStack(spacing: 0) {
                    HStack {
                        Label("Automatic cleanup", systemImage: "clock").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("Automatic cleanup", selection: $model.schedule) {
                            ForEach(CleanerModel.Schedule.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().frame(width: 130)
                        .accessibilityIdentifier("cleaner-schedule")
                    }
                    .padding(12)
                    Divider().opacity(0.2)
                    HStack {
                        Label("Forgotten screenshots", systemImage: "camera.viewfinder").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("Forgotten screenshots", selection: Binding(
                            get: { model.screenshotDays }, set: { model.screenshotDays = $0 })) {
                            ForEach(CleanerModel.screenshotChoices, id: \.label) { Text($0.label).tag($0.days ?? 0) }
                        }
                        .labelsHidden().frame(width: 130)
                        .accessibilityIdentifier("cleaner-screenshots")
                    }
                    .padding(12)
                    Divider().opacity(0.2)
                    Toggle(isOn: $model.thorough) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Look at recent items too", systemImage: "clock.arrow.circlepath").font(.system(size: 13, weight: .medium))
                            Text("Includes caches, build files and logs used in the last few days. Still review before cleaning.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .padding(12)
                    .accessibilityIdentifier("cleaner-thorough")
                }
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text("Automatic cleanup only handles the safe part: old caches, logs and forgotten screenshots on your Desktop, sent to the Trash. App data and the Trash itself are never touched without you.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if let last = model.lastAutomatic {
                    Text(last).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var scanning: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView().controlSize(.large)
            Text(model.stage == .working ? "Moving to the Trash…" : "Looking through your Library…").font(.headline)
            Text("Nothing is removed during a scan.").foregroundStyle(.secondary).font(.caption)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Review

    private let safeSections: [(CleanItem.Kind, String, String)] = [
        (.cache, "Caches", "archivebox"),
        (.log, "Logs", "doc.plaintext"),
        (.developer, "Developer junk", "hammer"),
        (.screenshot, "Forgotten screenshots", "camera.viewfinder"),
    ]
    private let optionalSections: [(CleanItem.Kind, String, String)] = [
        (.leftover, "Leftovers from uninstalled apps", "puzzlepiece.extension"),
        (.otherCache, "Other caches", "internaldrive"),
        (.trash, "Trash", "trash"),
    ]

    private var review: some View {
        VStack(spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.scan.items.isEmpty && !model.scan.trashNeedsAccess {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.seal").font(.system(size: 30)).foregroundStyle(.green)
                            Text("Nothing to clean").font(.headline)
                            Text("No old leftovers, caches or screenshots were found.").foregroundStyle(.secondary).font(.caption)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    if safeSections.contains(where: { !model.scan.items(of: $0.0).isEmpty }) {
                        heading("Safe cleanup", note: "Ticked for you. Rebuilt on their own.")
                        ForEach(safeSections, id: \.0) { kind, title, symbol in
                            let items = model.scan.items(of: kind)
                            if !items.isEmpty { section(kind, title, symbol, items) }
                        }
                    }
                    if optionalSections.contains(where: { !model.scan.items(of: $0.0).isEmpty }) {
                        heading("Optional, review first", note: "Never ticked for you.")
                        ForEach(optionalSections, id: \.0) { kind, title, symbol in
                            let items = model.scan.items(of: kind)
                            if !items.isEmpty { section(kind, title, symbol, items) }
                        }
                    }
                    if model.scan.trashNeedsAccess {
                        Label("The Trash couldn't be read. Allow Fluence Launcher to control Finder when asked, to include it.",
                              systemImage: "lock.fill")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 8) {
                button("Back", id: "cleaner-back", prominent: false) { model.reset() }
                button(model.selected.isEmpty ? "Nothing selected"
                       : "Move \(model.selected.count) to Trash · \(bytes(model.selectedBytes))",
                       id: "cleaner-review-run", prominent: true) { model.prepare() }
                    .disabled(model.selected.isEmpty)
            }
        }
    }

    private func heading(_ title: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
    }

    private func section(_ kind: CleanItem.Kind, _ title: String, _ symbol: String, _ items: [CleanItem]) -> some View {
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        let allOn = items.allSatisfy { model.selected.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol).foregroundStyle(.secondary)
                Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(bytes(total)).font(.system(size: 11)).foregroundStyle(.secondary)
                Button(allOn ? "None" : "All") { model.setAll(kind, on: !allOn) }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("cleaner-all-" + kind.rawValue)
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(items.prefix(40).enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().opacity(0.18).padding(.leading, 38) }
                    row(item)
                }
                if items.count > 40 {
                    Text("and \(items.count - 40) smaller ones").font(.caption).foregroundStyle(.secondary).padding(8)
                }
            }
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func row(_ item: CleanItem) -> some View {
        let isOn = Binding(get: { model.selected.contains(item.id) }, set: { _ in model.toggle(item) })
        return HStack(spacing: 10) {
            Toggle(item.title, isOn: isOn).toggleStyle(.checkbox).labelsHidden()
                .accessibilityIdentifier("cleaner-item-" + item.id)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.title).font(.system(size: 13)).lineLimit(1)
                    if item.mayHoldUserData && item.kind != .trash {
                        Text("may hold documents").font(.system(size: 10, weight: .medium)).foregroundStyle(.orange)
                    }
                }
                Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(bytes(item.bytes)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { model.toggle(item) }
    }

    // MARK: Confirm and done

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clean \(model.selected.count) item\(model.selected.count == 1 ? "" : "s")?").font(.headline)
            Label {
                Text(model.includesTrash
                     ? "The selected items go to the Trash, except the Trash itself, which is emptied for good and can't be undone."
                     : "The selected items move to the Trash, where you can put them back until you empty it.")
                    .font(.callout)
            } icon: {
                Image(systemName: model.includesTrash ? "exclamationmark.triangle.fill" : "arrow.uturn.backward.circle.fill")
                    .foregroundStyle(model.includesTrash ? Color.red : Color.orange)
            }
            .padding(10)
            .background((model.includesTrash ? Color.red : Color.orange).opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.selectedItems) { item in
                        HStack {
                            Text(item.title).font(.system(size: 12)).lineLimit(1)
                            Spacer()
                            Text(bytes(item.bytes)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .padding(10)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .scrollIndicators(.hidden)
            HStack(spacing: 8) {
                button("Cancel", id: "cleaner-cancel", prominent: false) { model.backToReview() }
                button(model.includesTrash ? "Clean and Empty Trash" : "Move to Trash", id: "cleaner-confirm", prominent: true) {
                    model.removeSelected()
                }
            }
        }
    }

    private var done: some View {
        let outcome = model.outcome
        return VStack(alignment: .leading, spacing: 12) {
            Text(outcome.failures.isEmpty && outcome.skipped.isEmpty ? "All done" : "Finished with some left behind").font(.headline)
            Label("\(outcome.movedItems) item\(outcome.movedItems == 1 ? "" : "s") cleaned, \(bytes(outcome.movedBytes)).",
                  systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityIdentifier("cleaner-result")
            if !outcome.skipped.isEmpty {
                Text("Left alone for safety: " + outcome.skipped.prefix(5).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let failure = outcome.failures.first {
                Text("Couldn't remove: \(failure)").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            button("Done", id: "cleaner-done", prominent: false) { model.reset() }
        }
    }

    // MARK: Helpers

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func button(_ title: String, id: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(prominent ? Color.accentColor : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
