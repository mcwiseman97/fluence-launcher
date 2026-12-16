import SwiftUI

struct AboutSettings: View {
    @State private var updater = AppUpdater.shared
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    private var version: String { info["CFBundleShortVersionString"] as? String ?? "–" }
    private var build: String { info["CFBundleVersion"] as? String ?? "–" }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 112, height: 112)
                        .accessibilityHidden(true)
                    Text("Fluence Launcher")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("about-name")
                    Text("A fast command palette for macOS.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .padding(.bottom, 10)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                LabeledContent("Version", value: version)
                    .accessibilityIdentifier("about-version")
                LabeledContent("Build", value: build)
                    .accessibilityIdentifier("about-build")
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
            } footer: {
                Text("Built with SwiftUI and Liquid Glass. Files are found with Spotlight, definitions come from the macOS Dictionary, and extensions run on JavaScriptCore.")
            }

            updatesSection
        }
        .formStyle(.settingsPage)
    }

    @ViewBuilder private var updatesSection: some View {
        Section {
            if let reason = updater.unavailableReason {
                Label(reason, systemImage: "arrow.down.circle.dotted")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("about-updates-unavailable")
            } else {
                LabeledContent {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                        .accessibilityIdentifier("about-check-updates")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(updateHeadline)
                        Text(updateDetail)
                            .font(.callout)
                            .foregroundStyle(updater.lastError == nil ? Color.secondary : Color.red)
                            .accessibilityIdentifier("about-updates-detail")
                    }
                }
                Toggle("Check for updates every day", isOn: $updater.automaticallyChecks)
                    .accessibilityIdentifier("about-updates-auto-check")
                Toggle("Download and install updates when Fluence quits", isOn: $updater.automaticallyInstalls)
                    .disabled(!updater.automaticallyChecks)
                    .accessibilityIdentifier("about-updates-auto-install")
            }
        } header: {
            Text("Updates")
        } footer: {
            if updater.isAvailable {
                Text("New versions come from Fluence's GitHub releases. Each one is signed, and Fluence won't install one that isn't.")
            }
        }
    }

    private var updateHeadline: String {
        if let pending = updater.available { return "Fluence \(pending.version) is available" }
        if !updater.canCheck { return "Checking for updates…" }
        if updater.lastError != nil { return "Couldn't check for updates" }
        return updater.confirmedUpToDate ? "Fluence is up to date" : "Fluence \(version) (\(build))"
    }

    private var updateDetail: String {
        if let error = updater.lastError { return error }
        guard let last = updater.lastChecked else { return "Fluence checks once a day." }
        return "Last checked " + last.formatted(.relative(presentation: .named))
    }
}

extension SettingsPane {
    @MainActor static let about = SettingsPane(
        id: "about", title: "About", symbol: "info.circle", tint: .indigo,
        showsHeader: false,
        content: { AnyView(AboutSettings()) }
    )
}
