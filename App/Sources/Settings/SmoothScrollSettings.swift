import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SmoothScrollSettings: View {
    @State private var scroll = SmoothScroll.shared
    @State private var showMore = false
    @State private var showApps = true
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $scroll.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Smooth scrolling").font(.body.weight(.medium))
                        Text("Turns each mouse wheel step into a short, gentle glide. The trackpad is not affected.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("smoothscroll-enable")

                if scroll.enabled, !trusted {
                    HStack {
                        Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                        Button("Retry") { scroll.sync(); trusted = AXIsProcessTrusted() }
                    }
                }

                slider("Scrolling speed", value: $scroll.speed, suffix: "", id: "smoothscroll-speed")

                DisclosureGroup("More options", isExpanded: $showMore) {
                    VStack(spacing: 10) {
                        slider("Response", value: $scroll.response, suffix: "%", id: "smoothscroll-response")
                        slider("Coast", value: $scroll.coast, suffix: "%", id: "smoothscroll-coast")
                    }
                    .padding(.top, 6)
                }
                .disabled(!scroll.enabled)

                DisclosureGroup("Apps to leave alone", isExpanded: $showApps) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(scroll.excluded, id: \.self) { id in
                            HStack {
                                Image(nsImage: icon(for: id)).resizable().frame(width: 22, height: 22)
                                Text(name(for: id))
                                Spacer()
                                Button { scroll.removeExcluded(id) } label: { Image(systemName: "minus.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .accessibilityLabel("Stop leaving \(name(for: id)) alone")
                            }
                        }
                        Button { addApp() } label: { Label("Add an app…", systemImage: "plus") }
                            .accessibilityIdentifier("smoothscroll-add-app")
                        Text("The wheel keeps its plain steps in these apps, for apps that read it their own way, like 3D and design tools.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
            }
        }
        .formStyle(.settingsPage)
        .onAppear { trusted = AXIsProcessTrusted() }
    }

    private func slider(_ title: String, value: Binding<Double>, suffix: String, id: String) -> some View {
        HStack {
            Text(title).frame(width: 130, alignment: .leading)
            Slider(value: value, in: 0...100, step: 5)
                .disabled(!scroll.enabled)
                .accessibilityIdentifier(id)
            Text("\(Int(value.wrappedValue))\(suffix)")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
        }
    }

    private func name(for id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func icon(for id: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { scroll.addExcluded(id) }
        }
    }
}

extension SettingsPane {
    @MainActor static let smoothScroll = SettingsPane(
        id: "smooth-scroll", title: "Smooth Scrolling", symbol: "scroll", tint: .blue,
        group: "Mac & Windows", subtitle: "Make a mouse wheel scroll as gently as a trackpad.",
        content: { AnyView(SmoothScrollSettings()) }
    )
}
