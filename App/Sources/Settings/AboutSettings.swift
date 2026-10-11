import SwiftUI

struct AboutSettings: View {
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    private var version: String { info["CFBundleShortVersionString"] as? String ?? "–" }
    private var build: String { info["CFBundleVersion"] as? String ?? "–" }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 14) {
                    Image(systemName: "command")
                        .font(.system(size: 44, weight: .medium))
                        .frame(width: 92, height: 92)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .accessibilityHidden(true)
                    Text("Fluence Launcher")
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityIdentifier("about-name")
                    Text("A fast command palette for macOS.")
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 16)

                Form {
                    Section {
                        LabeledContent("Version", value: version)
                            .accessibilityIdentifier("about-version")
                        LabeledContent("Build", value: build)
                            .accessibilityIdentifier("about-build")
                        LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                    }
                    Section {
                        EmptyView()
                    } footer: {
                        Text("Built with SwiftUI and Liquid Glass. Files are found with Spotlight, definitions come from the macOS Dictionary, and extensions run on JavaScriptCore.")
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .frame(height: 290)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

extension SettingsPane {
    @MainActor static let about = SettingsPane(
        id: "about", title: "About", symbol: "info.circle.fill", tint: .indigo,
        group: "About", showsHeader: false,
        content: { AnyView(AboutSettings()) }
    )
}
