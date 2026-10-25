import AppKit
import CryptoKit
import FluenceAI
import FluenceData
import Observation
import SwiftData
import SwiftUI
import UserNotifications
import VehlaDockWidgetSDK

/// `extension.json` of a Dock widget package. The layout matches Vehla's, so existing packages need no changes.
struct DockWidgetPackageManifest: Decodable {
    struct Widget: Decodable {
        var id: String
        var title: String
        var subtitle: String?
        var systemImage: String?
        var preferredPopupWidth: Double?
        var preferredPopupHeight: Double?
        var supportedSurfaces: [String]?
    }

    var apiVersion: Int
    var id: String
    var name: String
    var version: String?
    var description: String?
    var author: String?
    var runtime: String
    var entrypoint: String
    var capabilities: [String]?
    /// Names of Keychain-backed secrets the widget may read and write.
    var secrets: [String]?
    var dockWidgets: [Widget]
}

/// Loads Dock widget bundles from `~/Library/Application Support/Fluence Launcher/DockWidgets/` into the app.
///
/// A bundle is native code running in this process, so a package is only loaded after the user approves it,
/// and the approval is tied to a hash of its executable: a changed binary asks again. What a widget may do is
/// limited by the capabilities in its manifest: a bridge the manifest doesn't ask for is simply not handed over.
@MainActor
@Observable
final class ExternalDockWidgetHost {
    static let shared = ExternalDockWidgetHost()

    enum Status: Equatable {
        case loaded
        case needsApproval
        case failed(String)
    }

    struct Package: Identifiable {
        let id: String
        let manifest: DockWidgetPackageManifest
        let folder: URL
        var status: Status
        var widgetIDs: [String]
        var executableHash: String?
    }

    private(set) var packages: [Package] = []
    private(set) var widgets: [DockWidget] = []
    @ObservationIgnored private var loaded: [String: LoadedPackage] = [:]
    @ObservationIgnored private var contexts: [String: VehlaDockWidgetContext] = [:]
    @ObservationIgnored private var badges: [String: DockBadgeState] = [:]

    private final class LoadedPackage {
        let plugin: VehlaDockWidgetPlugin
        init(plugin: VehlaDockWidgetPlugin) { self.plugin = plugin }
    }

    private static let approvalsKey = "dockWidgetApprovals"
    private static let settingsKey = "dockWidgetBundleSettings"

    static var directory: URL { ExtensionPaths.support.appendingPathComponent("DockWidgets", isDirectory: true) }

    // MARK: Discovery

    /// Looks for packages and loads the approved ones. Bundles already loaded stay loaded: macOS cannot unload them.
    func reload() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        var found: [Package] = []
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            let manifestURL = folder.appendingPathComponent("extension.json")
            guard let data = try? Data(contentsOf: manifestURL) else { continue }
            guard let manifest = try? JSONDecoder().decode(DockWidgetPackageManifest.self, from: data) else {
                found.append(failure(folder: folder, id: folder.lastPathComponent, "extension.json couldn't be read."))
                continue
            }
            found.append(prepare(manifest, folder: folder))
        }
        packages = found
        rebuildWidgets()
        DockBarController.shared.layout()
    }

    private func failure(folder: URL, id: String, _ message: String) -> Package {
        let manifest = DockWidgetPackageManifest(apiVersion: 0, id: id, name: id, runtime: "", entrypoint: "", dockWidgets: [])
        return Package(id: id, manifest: manifest, folder: folder, status: .failed(message), widgetIDs: [])
    }

    private func prepare(_ manifest: DockWidgetPackageManifest, folder: URL) -> Package {
        var package = Package(id: manifest.id, manifest: manifest, folder: folder, status: .loaded, widgetIDs: [])
        guard manifest.runtime == "dockWidget" else { package.status = .failed("This package isn't a Dock widget (runtime “\(manifest.runtime)”)."); return package }
        guard manifest.apiVersion >= 2, manifest.apiVersion <= VehlaDockWidgetAPIVersion + 1 else {
            package.status = .failed("It needs Dock widget API \(manifest.apiVersion); this app supports up to \(VehlaDockWidgetAPIVersion).")
            return package
        }
        let bundleURL = folder.appendingPathComponent(manifest.entrypoint)
        guard bundleURL.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/"),
              FileManager.default.fileExists(atPath: bundleURL.path) else {
            package.status = .failed("The bundle “\(manifest.entrypoint)” is missing.")
            return package
        }
        package.executableHash = Self.executableHash(of: bundleURL)
        if loaded[manifest.id] != nil {
            package.widgetIDs = manifest.dockWidgets.map { Self.widgetKey(manifest.id, $0.id) }
            return package
        }
        guard let hash = package.executableHash, approvals[manifest.id] == hash else {
            package.status = .needsApproval
            return package
        }
        package.status = load(manifest, bundleURL: bundleURL)
        if package.status == .loaded { package.widgetIDs = manifest.dockWidgets.map { Self.widgetKey(manifest.id, $0.id) } }
        return package
    }

    static func widgetKey(_ packageID: String, _ widgetID: String) -> String { "ext:\(packageID):\(widgetID)" }

    private static func executableHash(of bundle: URL) -> String? {
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info), let name = plist["CFBundleExecutable"] as? String,
              let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/MacOS/\(name)"), options: .mappedIfSafe)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Approval and removal

    private var approvals: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: Self.approvalsKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.approvalsKey) }
    }

    /// Records approval for the package's current executable and loads it.
    func approve(_ packageID: String) {
        guard let package = packages.first(where: { $0.id == packageID }), let hash = package.executableHash else { return }
        var all = approvals
        all[packageID] = hash
        approvals = all
        reload()
    }

    func remove(_ packageID: String) {
        guard let package = packages.first(where: { $0.id == packageID }) else { return }
        try? FileManager.default.removeItem(at: package.folder)
        var all = approvals
        all[packageID] = nil
        approvals = all
        // A removed widget stops showing at once; its code stays in memory until the app restarts.
        loaded[packageID] = nil
        reload()
    }

    /// Copies a package folder (one containing `extension.json`) into the DockWidgets folder.
    func install(from source: URL) throws -> String {
        let manifestURL = source.appendingPathComponent("extension.json")
        let manifest = try JSONDecoder().decode(DockWidgetPackageManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.runtime == "dockWidget" else { throw CocoaError(.fileReadCorruptFile) }
        // The id names a folder that is deleted and replaced below, so it can only be one plain path component.
        guard !manifest.id.isEmpty, manifest.id.count <= 128, !manifest.id.hasPrefix("."),
              manifest.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
        else { throw CocoaError(.fileReadCorruptFile) }
        let destination = Self.directory.appendingPathComponent(manifest.id)
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.copyItem(at: source, to: destination)
        reload()
        return manifest.id
    }

    // MARK: Loading

    private func load(_ manifest: DockWidgetPackageManifest, bundleURL: URL) -> Status {
        guard let bundle = Bundle(url: bundleURL) else { return .failed("The bundle couldn't be opened.") }
        do { try bundle.loadAndReturnError() } catch { return .failed(error.localizedDescription) }
        guard let principal = bundle.principalClass as? NSObject.Type else { return .failed("The bundle has no principal class.") }
        guard let plugin = principal.init() as? VehlaDockWidgetPlugin else {
            return .failed("The principal class doesn't conform to the Dock widget plugin protocol.")
        }
        loaded[manifest.id] = LoadedPackage(plugin: plugin)
        return .loaded
    }

    private func rebuildWidgets() {
        var result: [DockWidget] = []
        for package in packages where package.status == .loaded {
            guard let plugin = loaded[package.id]?.plugin else { continue }
            for descriptor in plugin.widgets {
                guard package.manifest.dockWidgets.contains(where: { $0.id == descriptor.id }) else { continue }
                result.append(makeWidget(descriptor, package: package, plugin: plugin))
            }
        }
        widgets = result
    }

    // MARK: Building a widget

    private func makeWidget(_ descriptor: VehlaDockWidgetDescriptor, package: Package, plugin: VehlaDockWidgetPlugin) -> DockWidget {
        let key = Self.widgetKey(package.id, descriptor.id)
        let context = context(for: descriptor, package: package, plugin: plugin, key: key)
        let id = descriptor.id
        let badge = badges[key] ?? DockBadgeState()
        badges[key] = badge

        func surface(_ surface: VehlaDockWidgetSurface, phase: VehlaDockWidgetVisibilityPhase) -> AnyView {
            AnyView(DockSchemeOverride(fallback: DockWidgetTheme.current().isDark ? .dark : .light) {
                PluginSurface(plugin: plugin, widgetID: id, surface: surface, context: context, phase: phase)
            })
        }
        var widget = DockWidget(
            id: key, title: descriptor.title, symbol: descriptor.systemImage,
            tile: { surface(.compact, phase: .compact) },
            detail: { surface(.popup, phase: .popup) },
            detailSize: CGSize(width: descriptor.preferredPopupWidth, height: descriptor.preferredPopupHeight),
            close: { [weak plugin] in
                plugin?.widgetWillClose?(id)
                context.hostStopScheduledTasks()
            }
        )
        if descriptor.supportsSurface(.inline) {
            widget.inline = { surface(.inline, phase: .inline) }
            widget.inlineWidth = descriptor.preferredInlineWidth
        }
        widget.menuActions = descriptor.menuActions.map { DockMenuAction(id: $0.id, title: $0.title, symbol: $0.systemImage) }
        widget.performAction = { [weak plugin] action in plugin?.widget?(id, performAction: action) }
        widget.badge = badge
        return widget
    }

    private func context(for descriptor: VehlaDockWidgetDescriptor, package: Package, plugin: VehlaDockWidgetPlugin,
                         key: String) -> VehlaDockWidgetContext {
        if let existing = contexts[key] { return existing }
        let capabilities = Set(package.manifest.capabilities ?? [])
        let dataDirectory = ExtensionPaths.support.appendingPathComponent("DockWidgetData/\(package.id)", isDirectory: true)
        if capabilities.contains("persistentStorage") {
            try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        }
        let id = descriptor.id
        let secretNames = Set(package.manifest.secrets ?? [])
        let secrets = KeychainSecretStore(service: "com.mcwiseman.FluenceLauncher.dockwidgets")
        func account(_ name: String) -> String { "\(package.id).\(name)" }

        let theme = Self.theme()
        let appBridge: VehlaDockWidgetAppBridge? = capabilities.contains("appActions") ? Self.appBridge() : nil
        let aiBridge: VehlaDockWidgetLocalAIBridge? = capabilities.contains("localAI") ? Self.aiBridge() : nil

        let context = VehlaDockWidgetContext(
            packageID: package.id, widgetID: id, dataDirectory: dataDirectory, theme: theme,
            clipboard: nil, localAI: aiBridge, app: appBridge,
            secretLookup: { name in secretNames.contains(name) ? secrets.secret(for: account(name)) : nil },
            secretStore: secretNames.isEmpty ? nil : { name, value in
                guard secretNames.contains(name) else { throw VehlaDockWidgetSecretError.updatesUnavailable }
                try secrets.setSecret(value, for: account(name))
            },
            secretRemove: secretNames.isEmpty ? nil : { name in
                guard secretNames.contains(name) else { throw VehlaDockWidgetSecretError.removalUnavailable }
                try secrets.setSecret(nil, for: account(name))
            },
            invalidationHandler: {},
            actionHandler: { action in
                MainActor.assumeIsolated {
                    switch action {
                    case .copyText(let text):
                        guard capabilities.contains("clipboardWrite") else { return NSLog("[dock widget %@] copyText needs the clipboardWrite capability", key) }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    case .openURL(let url):
                        guard capabilities.contains("openURL"), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                            return NSLog("[dock widget %@] openURL needs the openURL capability and an http(s) address", key)
                        }
                        WebOpener.open(url)
                    case .showMessage(let message):
                        NSLog("[dock widget %@] %@", key, message)
                    case .notify(let title, let body):
                        guard capabilities.contains("notifications") else { return NSLog("[dock widget %@] notify needs the notifications capability", key) }
                        Self.notify(title: title, body: body)
                    }
                }
            }
        )

        let stored = Self.storedSettings(for: key)
        let settings = VehlaDockWidgetSettings(descriptors: descriptor.settingDescriptors, stored: stored)
        let badge = badges[key] ?? DockBadgeState()
        badges[key] = badge
        context.attachHost(
            settings: settings, capabilities: capabilities,
            badge: { text, tint in
                MainActor.assumeIsolated {
                    badge.text = text
                    badge.tint = tint.map(Color.init(nsColor:)) ?? .red
                }
            },
            popup: { open in MainActor.assumeIsolated { DockBarController.shared.setPopup(open, for: key) } },
            log: { message, level in NSLog("[dock widget %@] %@: %@", key, String(describing: level), message) }
        )
        contexts[key] = context
        return context
    }

    // MARK: Settings

    private static func storedSettings(for key: String) -> [String: String] {
        let all = UserDefaults.standard.dictionary(forKey: settingsKey) as? [String: [String: String]] ?? [:]
        return all[key] ?? [:]
    }

    func settingDescriptors(for widgetKey: String) -> [VehlaDockWidgetSettingDescriptor] {
        for package in packages {
            guard let plugin = loaded[package.id]?.plugin else { continue }
            for descriptor in plugin.widgets where Self.widgetKey(package.id, descriptor.id) == widgetKey {
                return descriptor.settingDescriptors
            }
        }
        return []
    }

    func settingValue(_ key: String, widgetKey: String, default value: String) -> String {
        contexts[widgetKey]?.settings.string(key) ?? Self.storedSettings(for: widgetKey)[key] ?? value
    }

    func setSetting(_ value: String, for key: String, widgetKey: String) {
        var all = UserDefaults.standard.dictionary(forKey: Self.settingsKey) as? [String: [String: String]] ?? [:]
        all[widgetKey, default: [:]][key] = value
        UserDefaults.standard.set(all, forKey: Self.settingsKey)
        contexts[widgetKey]?.settings.update(key, to: value)
        for package in packages {
            guard let plugin = loaded[package.id]?.plugin else { continue }
            for descriptor in plugin.widgets where Self.widgetKey(package.id, descriptor.id) == widgetKey {
                plugin.widget?(descriptor.id, settingDidChange: key)
            }
        }
    }

    /// Releases scheduled tasks and tells widgets the app is quitting.
    func shutdown() {
        for widget in widgets { widget.close?() }
    }

    // MARK: Bridges

    private static func theme() -> VehlaDockWidgetTheme {
        let current = DockWidgetTheme.current()
        return VehlaDockWidgetTheme(
            isDark: current.isDark, accentColor: current.accentColor, primaryTextColor: current.primaryTextColor,
            secondaryTextColor: current.secondaryTextColor, tileTextColor: current.tileTextColor,
            surfaceColor: .windowBackgroundColor, separatorColor: .separatorColor
        )
    }

    private static func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private static func appBridge() -> VehlaDockWidgetAppBridge {
        VehlaDockWidgetAppBridge(
            currentContextHandler: { nil },
            publishHandler: { _ in false },
            actionHandler: { action, shared in
                switch action {
                case .addToNotes:
                    guard let container = AppDelegate.shared?.dataContainer else { return false }
                    let text = shared.body ?? ""
                    container.mainContext.insert(Note(body: shared.title.isEmpty ? text : shared.title + "\n\n" + text))
                    return (try? container.mainContext.save()) != nil
                case .askAI:
                    guard let delegate = AppDelegate.shared else { return false }
                    delegate.showLauncher()
                    delegate.navigation.path.append(.chat(ChatLaunch(prompt: [shared.title, shared.body].compactMap { $0 }.joined(separator: "\n\n"))))
                    return true
                case .copyDetails:
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString([shared.title, shared.subtitle, shared.body].compactMap { $0 }.joined(separator: "\n"), forType: .string)
                    return true
                case .createReminder, .runSpeedTest:
                    return false
                }
            },
            timerHandler: { label, duration, _ in
                guard duration > 0 else { return false }
                TimerService.shared.start(seconds: duration, label: label ?? "Timer")
                return true
            }
        )
    }

    private static func aiBridge() -> VehlaDockWidgetLocalAIBridge {
        VehlaDockWidgetLocalAIBridge(
            availabilityHandler: { AISettings.shared.isUsable(AISettings.shared.resolvedDefault) },
            statusHandler: {
                let provider = AISettings.shared.resolvedDefault
                return AISettings.shared.isUsable(provider) ? provider.name + " · " + provider.model : "Set up Ask AI in Settings"
            },
            completionHandler: { messages in
                let settings = AISettings.shared
                let provider = settings.resolvedDefault
                let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n")
                let turns = messages.filter { $0.role != .system }.map {
                    ChatTurn(role: $0.role == .assistant ? .assistant : .user, content: $0.content)
                }
                var text = ""
                for try await piece in settings.client(for: provider).stream(turns: turns, system: system, model: provider.model) {
                    text += piece
                }
                return text
            }
        )
    }
}

// MARK: - Hosting a plugin's view controller

/// Embeds the view controller a plugin makes for one surface, and reports when it enters and leaves the screen.
private struct PluginSurface: NSViewControllerRepresentable {
    let plugin: VehlaDockWidgetPlugin
    let widgetID: String
    let surface: VehlaDockWidgetSurface
    let context: VehlaDockWidgetContext
    let phase: VehlaDockWidgetVisibilityPhase

    final class Coordinator {
        let plugin: VehlaDockWidgetPlugin
        let widgetID: String
        let context: VehlaDockWidgetContext
        let phase: VehlaDockWidgetVisibilityPhase
        init(plugin: VehlaDockWidgetPlugin, widgetID: String, context: VehlaDockWidgetContext, phase: VehlaDockWidgetVisibilityPhase) {
            self.plugin = plugin
            self.widgetID = widgetID
            self.context = context
            self.phase = phase
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(plugin: plugin, widgetID: widgetID, context: context, phase: phase)
    }

    func makeNSViewController(context ctx: Context) -> NSViewController {
        do {
            let controller = try plugin.makeViewController(widgetID: widgetID, surface: surface, context: context)
            // The surface is now showing.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    context.hostVisibilityChanged(true)
                    plugin.widget?(widgetID, didEnter: phase)
                }
            }
            return controller
        } catch {
            let controller = NSViewController()
            let label = NSTextField(wrappingLabelWithString: "This widget couldn't start: \(error.localizedDescription)")
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 11)
            controller.view = label
            return controller
        }
    }

    func updateNSViewController(_ controller: NSViewController, context ctx: Context) {}

    @MainActor
    static func dismantleNSViewController(_ controller: NSViewController, coordinator: Coordinator) {
        // A closed popup leaves the tile showing; a removed tile leaves nothing showing.
        if coordinator.phase == .popup {
            coordinator.plugin.widget?(coordinator.widgetID, didEnter: .compact)
        } else {
            coordinator.context.hostVisibilityChanged(false)
            coordinator.plugin.widget?(coordinator.widgetID, didEnter: .hidden)
        }
    }
}
