import Foundation

/// What an extension may ask the user for. Declared in `manifest.json`; the user sees them before installing
/// and can switch them off later in Settings → Extensions.
public enum ExtensionPermission: String, CaseIterable, Codable, Hashable, Sendable {
    case clipboardRead = "clipboard.read"
    case clipboardWrite = "clipboard.write"
    case network
    case storage

    public var title: String {
        switch self {
        case .clipboardRead: "Read the clipboard"
        case .clipboardWrite: "Change the clipboard"
        case .network: "Use the internet"
        case .storage: "Save its own data on this Mac"
        }
    }

    /// One sentence for the install prompt.
    public var warning: String {
        switch self {
        case .clipboardRead: "It can see whatever you have copied, including passwords you copy."
        case .clipboardWrite: "It can replace what is on your clipboard."
        case .network: "It can send and receive data over the internet (https only)."
        case .storage: "It can keep a small amount of data (up to 256 KB) between runs."
        }
    }

    public var symbol: String {
        switch self {
        case .clipboardRead: "doc.on.clipboard"
        case .clipboardWrite: "doc.on.doc"
        case .network: "network"
        case .storage: "internaldrive"
        }
    }
}

/// One entry an extension adds to the launcher. An extension without a `commands` list has a single command named after itself.
public struct ExtensionCommand: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String?
    /// SF Symbol name; defaults to the extension's icon.
    public var icon: String?
    /// Extra words that find this command when typed in the launcher.
    public var keywords: [String]?

    public init(id: String, name: String, summary: String? = nil, icon: String? = nil, keywords: [String]? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.icon = icon
        self.keywords = keywords
    }

    public static let defaultID = "default"
}

/// `manifest.json` at the root of an extension folder. See docs/extensions.md.
public struct ExtensionManifest: Codable, Hashable, Identifiable, Sendable {
    /// Reverse-DNS identifier, for example `com.example.text-tools`. Also the install folder name.
    public var id: String
    public var name: String
    /// Semantic version, `1.2.3`. Required for anything published to a registry.
    public var version: String?
    public var author: String?
    public var summary: String?
    /// SF Symbol name shown next to the command.
    public var icon: String?
    /// Script file inside the extension folder. Defaults to `main.js`.
    public var main: String?
    public var homepage: String?
    /// The oldest Fluence Launcher version this extension works with.
    public var minAppVersion: String?
    /// Words that find the extension's default command.
    public var keywords: [String]?
    /// Powers the extension asks for. Omit the field for the legacy default (clipboard only).
    public var permissions: [String]?
    /// With the `network` permission, the only hosts `fetch` may reach. Omit to allow any https host.
    public var hosts: [String]?
    public var commands: [ExtensionCommand]?

    public init(id: String, name: String, version: String? = nil, author: String? = nil, summary: String? = nil, icon: String? = nil,
                main: String? = nil, homepage: String? = nil, minAppVersion: String? = nil, keywords: [String]? = nil,
                permissions: [String]? = nil, hosts: [String]? = nil, commands: [ExtensionCommand]? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.summary = summary
        self.icon = icon
        self.main = main
        self.homepage = homepage
        self.minAppVersion = minAppVersion
        self.keywords = keywords
        self.permissions = permissions
        self.hosts = hosts
        self.commands = commands
    }

    public var displayVersion: String { version ?? "0.0.0" }

    /// The permissions the extension asks for. A manifest with no `permissions` field is from before permissions
    /// existed and keeps the clipboard access it always had.
    public var requestedPermissions: Set<ExtensionPermission> {
        guard let permissions else { return [.clipboardRead, .clipboardWrite] }
        return Set(permissions.compactMap(ExtensionPermission.init(rawValue:)))
    }

    /// The launcher entries: the declared commands, or one named after the extension.
    public var resolvedCommands: [ExtensionCommand] {
        if let commands, !commands.isEmpty { return commands }
        return [ExtensionCommand(id: ExtensionCommand.defaultID, name: name, summary: summary, icon: icon, keywords: keywords)]
    }

    /// Everything wrong with the manifest, as sentences for the extension's author. Empty means valid.
    public func validate() -> [String] {
        var problems: [String] = []
        let idPattern = #"^[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+$"#
        if id.range(of: idPattern, options: .regularExpression) == nil {
            problems.append("“id” must be reverse-DNS in lowercase, like com.example.my-extension.")
        }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("“name” is empty.") }
        if let version, SemanticVersion(version) == nil { problems.append("“version” must look like 1.2.3.") }
        if let minAppVersion, SemanticVersion(minAppVersion) == nil { problems.append("“minAppVersion” must look like 1.2.3.") }
        if let main, main.hasPrefix("/") || main.contains("..") { problems.append("“main” must be a file inside the extension folder.") }
        for name in permissions ?? [] where ExtensionPermission(rawValue: name) == nil {
            problems.append("Unknown permission “\(name)”. Known: " + ExtensionPermission.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        if let hosts, !(permissions ?? []).contains(ExtensionPermission.network.rawValue), !hosts.isEmpty {
            problems.append("“hosts” only applies with the network permission.")
        }
        let ids = (commands ?? []).map(\.id)
        if Set(ids).count != ids.count { problems.append("Command ids must be unique.") }
        for command in commands ?? [] where command.id.isEmpty || command.name.isEmpty {
            problems.append("Every command needs an “id” and a “name”.")
        }
        return problems
    }
}

/// The JSON object an extension's `run(query)` function returns. The launcher
/// maps it onto native SwiftUI views; extensions never draw their own UI.
public struct ExtensionResponse: Codable, Hashable, Sendable {
    public var title: String?
    public var items: [ExtensionItem]

    public init(title: String? = nil, items: [ExtensionItem] = []) {
        self.title = title
        self.items = items
    }
}

public struct ExtensionItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    /// SF Symbol name.
    public var icon: String?
    public var action: ExtensionAction?

    public init(id: String, title: String, subtitle: String? = nil, icon: String? = nil, action: ExtensionAction? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.action = action
    }
}

/// What happens when the user presses return on an item.
/// Encoded as `{ "type": "copy", "text": "…" }` or `{ "type": "open", "url": "…" }`.
public enum ExtensionAction: Codable, Hashable, Sendable {
    case copy(text: String)
    case open(url: URL)

    private enum CodingKeys: String, CodingKey { case type, text, url }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "copy":
            self = .copy(text: try container.decode(String.self, forKey: .text))
        case "open":
            self = .open(url: try container.decode(URL.self, forKey: .url))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown action type \"\(type)\"")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .copy(let text):
            try container.encode("copy", forKey: .type)
            try container.encode(text, forKey: .text)
        case .open(let url):
            try container.encode("open", forKey: .type)
            try container.encode(url, forKey: .url)
        }
    }
}

public struct ExtensionLogEntry: Hashable, Sendable {
    public enum Level: String, Sendable { case log, warn, error }

    public var extensionID: String
    public var level: Level
    public var message: String
    public var date: Date

    public init(extensionID: String, level: Level, message: String, date: Date = .now) {
        self.extensionID = extensionID
        self.level = level
        self.message = message
        self.date = date
    }
}

public enum ExtensionError: Error, LocalizedError, Equatable {
    case unknownExtension(String)
    case scriptUnreadable(String)
    case missingRunFunction
    case javaScriptException(String)
    case invalidResponse(String)
    case invalidManifest([String])
    case permissionDenied(ExtensionPermission)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .unknownExtension(let id): "No extension with the identifier \"\(id)\" is loaded."
        case .scriptUnreadable(let path): "The extension script at \(path) could not be read."
        case .missingRunFunction: "The extension does not define a global run(query) function."
        case .javaScriptException(let message): "JavaScript error: \(message)"
        case .invalidResponse(let reason): "The extension returned an invalid response: \(reason)"
        case .invalidManifest(let problems): "manifest.json has problems: " + problems.joined(separator: " ")
        case .permissionDenied(let permission): "The extension needs the “\(permission.rawValue)” permission."
        case .timedOut: "The extension took too long to answer."
        }
    }
}
