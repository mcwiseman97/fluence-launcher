import SwiftUI

struct AboutSettings: View {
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
        }
        .formStyle(.settingsPage)
    }
}

extension SettingsPane {
    @MainActor static let about = SettingsPane(
        id: "about", title: "About", symbol: "info.circle", tint: .indigo,
        group: "About", showsHeader: false,
        content: { AnyView(AboutSettings()) }
    )
}
