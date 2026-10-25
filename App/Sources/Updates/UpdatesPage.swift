import SwiftUI

/// The menu bar panel's Updates page: what is out of date across Homebrew, npm, pipx and the App Store, with a button per item and one for all.
struct UpdatesTab: View {
    @State private var service = UpdateService.shared

    var body: some View {
        VStack(spacing: 10) {
            summary
            if service.items.isEmpty { empty } else { list }
            footer
        }
        .onAppear {
            // Opening the page refreshes a stale list without a Homebrew fetch; the 3-hour check does that.
            if !service.busy, service.lastChecked.map({ Date().timeIntervalSince($0) > 900 }) ?? true {
                Task { await service.check(refreshIndexes: false) }
            }
        }
    }

    // MARK: Summary and actions

    private var summary: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 15, weight: .semibold))
                Text(subline).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("updates-status")
            }
            Spacer(minLength: 0)
            if service.checking {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await service.check() } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.10), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).disabled(service.busy)
                .help("Check now")
                .accessibilityLabel("Check for updates")
                .accessibilityIdentifier("updates-check")
            }
        }
        .padding(.horizontal, 4)
    }

    private var headline: String {
        if service.checking { return "Checking…" }
        let n = service.pendingCount
        return n == 0 ? "Everything is up to date" : "\(n) update\(n == 1 ? "" : "s") available"
    }

    private var subline: String {
        if let error = service.checkError { return error }
        guard let last = service.lastChecked else { return "Not checked yet" }
        let names = service.detected.isEmpty ? "" : " · " + sourceSummary
        return "Checked " + last.formatted(.relative(presentation: .named)) + names
    }

    private var sourceSummary: String {
        var parts: [String] = []
        if service.detected.contains(.brewFormula) { parts.append("Homebrew") }
        if service.detected.contains(.npm) { parts.append("npm") }
        if service.detected.contains(.pipx) { parts.append("pipx") }
        if service.detected.contains(.appStore) { parts.append("App Store") }
        return parts.joined(separator: ", ")
    }

    // MARK: List

    private var empty: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: service.checking ? "arrow.triangle.2.circlepath" : "checkmark.seal")
                .font(.system(size: 32)).foregroundStyle(service.checking ? Color.secondary : .green)
            Text(service.checking ? "Looking for updates…" : "Nothing to update").font(.headline)
            if !service.checking {
                Text(service.detected.isEmpty && service.lastChecked != nil
                     ? "No package managers were found."
                     : "Homebrew, npm, pipx and the Mac App Store (with mas) are checked every 3 hours.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(UpdateService.Source.allCases, id: \.self) { source in
                    let rows = service.items.filter { $0.source == source }
                    if !rows.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: source.symbol).foregroundStyle(.secondary)
                                Text(source.title.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 4)
                            VStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Divider().opacity(0.18).padding(.leading, 12) }
                                    row(item)
                                }
                            }
                            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func row(_ item: UpdateService.Item) -> some View {
        let state = service.state(of: item)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 13)).lineLimit(1)
                Group {
                    switch state {
                    case .failed(let message): Text(message).foregroundStyle(.orange)
                    case .appMissing: Text("The app was deleted. Forget it to stop checking.").foregroundStyle(.orange)
                    case .forgotten: Text("Removed from Homebrew").foregroundStyle(.green)
                    case .needsAdmin: Text("Needs admin. Update it in Terminal.").foregroundStyle(.orange)
                    case .done: Text("Updated to \(item.latest)").foregroundStyle(.green)
                    default: Text(versionLine(item)).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11)).lineLimit(1)
            }
            Spacer(minLength: 6)
            trailing(item, state)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("updates-row-" + item.id)
    }

    private func versionLine(_ item: UpdateService.Item) -> String {
        item.current.isEmpty ? item.latest : "\(item.current) → \(item.latest)"
    }

    @ViewBuilder
    private func trailing(_ item: UpdateService.Item, _ state: UpdateService.State?) -> some View {
        switch state {
        case .running: ProgressView().controlSize(.small)
        case .queued: Text("Waiting").font(.system(size: 11)).foregroundStyle(.secondary)
        case .done, .forgotten: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .appMissing:
            Button("Forget") { service.forget(item) }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(.white.opacity(0.12), in: Capsule())
                .disabled(service.busy)
                .help("Removes Homebrew's record of this cask. Nothing in Applications is touched.")
                .accessibilityIdentifier("updates-forget-" + item.id)
        case .needsAdmin: Image(systemName: "lock.fill").foregroundStyle(.orange).help("Needs administrator rights")
        case .failed, nil:
            if item.needsAdmin {
                Image(systemName: "lock.fill").foregroundStyle(.orange).help("Needs administrator rights")
            } else {
                Button(state == nil ? "Update" : "Retry") { service.update(item) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: Capsule())
                    .disabled(service.busy)
                    .opacity(service.busy ? 0.5 : 1)
                    .accessibilityIdentifier("updates-run-" + item.id)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 8) {
            Button {
                if service.batchRunning { service.stop() } else { service.updateAll() }
            } label: {
                Text(service.batchRunning ? (service.stopRequested ? "Stopping after this one…" : "Stop")
                     : "Update All")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Color.accentColor.opacity(canUpdateAll || service.batchRunning ? 1 : 0.3),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!(canUpdateAll || service.batchRunning) || service.stopRequested)
            .accessibilityIdentifier("updates-all")
            if service.hasBrew {
                HStack(spacing: 8) {
                    Button { service.cleanUp() } label: {
                        Label("Clean up Homebrew", systemImage: "sparkles").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.white.opacity(0.10), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).disabled(service.busy)
                    .help("Removes old downloads and superseded versions")
                    .accessibilityIdentifier("updates-cleanup")
                    if service.cleaning { ProgressView().controlSize(.small) }
                    if let result = service.cleanupResult {
                        Text(result).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            .accessibilityIdentifier("updates-cleanup-result")
                    }
                    Spacer(minLength: 0)
                }
            }
            Toggle(isOn: $service.autoCheck) {
                Text("Check every 3 hours in the background").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch).controlSize(.mini)
            .accessibilityIdentifier("updates-auto")
            Text("Never asks for a password. Anything that needs administrator rights is skipped.")
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var canUpdateAll: Bool {
        !service.busy && service.pending.contains { !$0.needsAdmin && service.states[$0.id] != .needsAdmin && service.states[$0.id] != .appMissing }
    }
}
