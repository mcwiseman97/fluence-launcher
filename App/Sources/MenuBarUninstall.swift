import AppKit
import FluenceApps
import Observation
import SwiftUI

/// The menu bar panel's page for removing several apps at once, each with the files it left in your Library.
/// Everything goes to the Trash, so nothing is gone for good until the Trash is emptied.
@MainActor
@Observable
final class BulkUninstaller {
    static let shared = BulkUninstaller()

    enum Stage { case list, confirm, working, done }

    struct Outcome: Identifiable {
        let id = UUID()
        let name: String
        let succeeded: Bool
        let detail: String
    }

    private(set) var stage = Stage.list
    private(set) var apps: [AppEntry] = []
    var selected: Set<String> = []
    private(set) var plans: [UninstallPlan] = []
    private(set) var outcomes: [Outcome] = []
    private(set) var currentName = ""

    /// Apps that may be offered: not system apps, not protected, and ones this user is allowed to delete.
    func reload() {
        let protectedIDs = Set([Bundle.main.bundleIdentifier].compactMap { $0 })
        let all = AppDelegate.shared?.appIndex.apps ?? []
        apps = all
            .filter { AppRemoval.removability(of: $0.url, protectedBundleIdentifiers: protectedIDs).isRemovable }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        selected = selected.filter { path in apps.contains { $0.id == path } }
    }

    func refresh() async {
        await AppDelegate.shared?.appIndex.reload()
        reload()
    }

    func isRunning(_ app: AppEntry) -> Bool { AppActionRunner.runningApplication(at: app.url) != nil }

    // MARK: Flow

    func prepare() {
        let chosen = apps.filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return }
        plans = chosen.map { Uninstaller.plan(for: $0.url) }
        stage = .confirm
    }

    func cancel() {
        plans = []
        stage = .list
    }

    func finish() {
        outcomes = []
        stage = .list
        reload()
    }

    var runningPlans: [UninstallPlan] {
        plans.filter { AppActionRunner.runningApplication(at: $0.app) != nil }
    }

    /// Removes the planned apps. Running apps are asked to quit and, if they don't, force quit when `killRunning`;
    /// otherwise they are left alone and reported.
    func run(killRunning: Bool, skipRunning: Bool = false) {
        let todo = skipRunning ? plans.filter { AppActionRunner.runningApplication(at: $0.app) == nil } : plans
        guard !todo.isEmpty else { cancel(); return }
        stage = .working
        outcomes = []
        Task {
            for plan in todo {
                currentName = plan.name
                if let running = AppActionRunner.runningApplication(at: plan.app) {
                    running.terminate()
                    await Self.wait(for: running, seconds: 4)
                    if !running.isTerminated, killRunning {
                        running.forceTerminate()
                        await Self.wait(for: running, seconds: 3)
                    }
                    if !running.isTerminated {
                        outcomes.append(Outcome(name: plan.name, succeeded: false, detail: "Still running, so nothing was removed."))
                        continue
                    }
                }
                let result = await Task.detached { Uninstaller.perform(plan) }.value
                if result.appRemoved {
                    AppDelegate.shared?.usage.forget(AppEntry(name: plan.name, url: plan.app).launcherID)
                }
                if result.isComplete {
                    let extra = result.trashed.count - 1
                    outcomes.append(Outcome(name: plan.name, succeeded: true,
                                            detail: extra > 0 ? "Moved to the Trash with \(extra) related file\(extra == 1 ? "" : "s")." : "Moved to the Trash."))
                } else if result.appRemoved {
                    let first = result.failures.first.map { ($0.url.path as NSString).abbreviatingWithTildeInPath } ?? ""
                    outcomes.append(Outcome(name: plan.name, succeeded: false,
                                            detail: "The app was removed, but \(result.failures.count) related file\(result.failures.count == 1 ? "" : "s") couldn't be: \(first)"))
                } else {
                    outcomes.append(Outcome(name: plan.name, succeeded: false,
                                            detail: result.failures.first?.message ?? "Couldn't be removed."))
                }
            }
            plans = []
            selected = []
            await refresh()
            stage = .done
        }
    }

    private static func wait(for app: NSRunningApplication, seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !app.isTerminated, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

// MARK: - Page

struct UninstallTab: View {
    @State private var model = BulkUninstaller.shared
    @State private var query = ""

    var body: some View {
        Group {
            switch model.stage {
            case .list: list
            case .confirm: confirm
            case .working: working
            case .done: done
            }
        }
        .task { await model.refresh() }
    }

    // MARK: List

    private var visible: [AppEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? model.apps : model.apps.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    private var list: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find an app", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("uninstall-search")
                if !model.selected.isEmpty {
                    Button("Clear \(model.selected.count)") { model.selected = [] }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("uninstall-clear")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { app in row(app) }
                    if visible.isEmpty {
                        Text(model.apps.isEmpty ? "Looking for apps…" : "No app matches \u{201C}\(query)\u{201D}.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
                    }
                }
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .scrollIndicators(.hidden)

            Text("System apps and apps you can't delete aren't listed.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)

            Button { model.prepare() } label: {
                Label(model.selected.isEmpty ? "Uninstall Completely"
                      : "Uninstall \(model.selected.count) Completely", systemImage: "trash")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(model.selected.isEmpty ? Color.red.opacity(0.25) : Color.red.opacity(0.85),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white.opacity(model.selected.isEmpty ? 0.5 : 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.selected.isEmpty)
            .accessibilityIdentifier("uninstall-run")
        }
    }

    private func row(_ app: AppEntry) -> some View {
        let isOn = Binding(get: { model.selected.contains(app.id) },
                           set: { if $0 { model.selected.insert(app.id) } else { model.selected.remove(app.id) } })
        return HStack(spacing: 10) {
            Toggle(app.name, isOn: isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityIdentifier("uninstall-app-" + app.id)
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                .resizable().frame(width: 28, height: 28)
            Text(app.name).lineLimit(1)
            Spacer(minLength: 6)
            if model.isRunning(app) {
                Text("Running").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { isOn.wrappedValue.toggle() }
    }

    // MARK: Confirm

    private var confirm: some View {
        let running = model.runningPlans
        return VStack(alignment: .leading, spacing: 12) {
            Text("Uninstall \(model.plans.count) app\(model.plans.count == 1 ? "" : "s") completely?")
                .font(.headline)
            Label {
                Text("The apps and every related file listed below (preferences, caches, containers, logs) will be moved to the Trash. You can put them back from the Trash until you empty it.")
                    .font(.callout)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .padding(10)
            .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.plans) { plan in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 3) {
                                if plan.leftovers.isEmpty {
                                    Text("No related files found.").font(.caption).foregroundStyle(.secondary)
                                }
                                ForEach(plan.leftovers, id: \.path) { url in
                                    Text((url.path as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: plan.app.path)).resizable().frame(width: 22, height: 22)
                                Text(plan.name).lineLimit(1)
                                Spacer()
                                Text(plan.leftovers.isEmpty ? "app only" : "+ \(plan.leftovers.count) files")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(10)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .scrollIndicators(.hidden)

            if !running.isEmpty {
                Label {
                    Text("Open now: \(running.map(\.name).joined(separator: ", ")). Apps that are open often can't be removed. Quit them first?")
                        .font(.callout)
                } icon: {
                    Image(systemName: "bolt.horizontal.circle.fill").foregroundStyle(.yellow)
                }
                .padding(10)
                .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(spacing: 8) {
                if running.isEmpty {
                    action("Move to Trash", id: "uninstall-confirm", prominent: true) { model.run(killRunning: false) }
                } else {
                    action("Quit Open Apps and Uninstall", id: "uninstall-confirm-quit", prominent: true) { model.run(killRunning: true) }
                    if running.count < model.plans.count {
                        action("Skip Open Apps", id: "uninstall-skip-running", prominent: false) {
                            model.run(killRunning: false, skipRunning: true)
                        }
                    }
                }
                action("Cancel", id: "uninstall-cancel", prominent: false) { model.cancel() }
            }
        }
    }

    private func action(_ title: String, id: String, prominent: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(prominent ? Color.red.opacity(0.85) : Color.white.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: Working and done

    private var working: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView().controlSize(.large)
            Text("Uninstalling \(model.currentName)…").font(.headline)
            Text("\(model.outcomes.count) of \(model.plans.count) done").foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.outcomes.allSatisfy(\.succeeded) ? "All done" : "Finished with some problems").font(.headline)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.outcomes) { outcome in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: outcome.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(outcome.succeeded ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(outcome.name).font(.subheadline.weight(.medium))
                                Text(outcome.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("uninstall-result-" + outcome.name)
                    }
                }
            }
            .scrollIndicators(.hidden)
            action("Done", id: "uninstall-done", prominent: false) { model.finish() }
        }
    }
}
