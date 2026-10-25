import Foundation

/// Where an installed extension came from.
public struct InstalledExtension: Codable, Hashable, Sendable {
    public var id: String
    public var version: String
    /// "folder", "zip" or "registry".
    public var source: String
    public var installedAt: Date

    public init(id: String, version: String, source: String, installedAt: Date = Date()) {
        self.id = id
        self.version = version
        self.source = source
        self.installedAt = installedAt
    }
}

public enum InstallError: LocalizedError, Equatable {
    case notAnExtension
    case unreadableManifest(String)
    case invalidManifest([String])
    case missingScript(String)
    case unsafeArchive(String)
    case tooLarge
    case unzipFailed
    case alreadyBuiltIn(String)

    public var errorDescription: String? {
        switch self {
        case .notAnExtension: "That isn't an extension: there is no manifest.json at its top level."
        case .unreadableManifest(let reason): "manifest.json couldn't be read: \(reason)"
        case .invalidManifest(let problems): "manifest.json has problems: " + problems.joined(separator: " ")
        case .missingScript(let name): "The script “\(name)” named in manifest.json is missing."
        case .unsafeArchive(let reason): "The package was refused: \(reason)"
        case .tooLarge: "The package is larger than 20 MB or has too many files."
        case .unzipFailed: "The zip file couldn't be opened."
        case .alreadyBuiltIn(let id): "“\(id)” ships with Fluence Launcher and can't be replaced."
        }
    }
}

/// Installs extensions from a folder or a zip file into the Extensions folder, and removes them.
/// Everything is checked before anything is moved, so a bad package never leaves a half-installed extension.
public enum ExtensionInstaller {
    public static let maxBytes = 20 * 1024 * 1024
    public static let maxFiles = 500
    private static let recordsName = ".installed.json"

    // MARK: Validation

    /// Reads and checks the extension in `folder`.
    public static func validate(folder: URL) throws -> ExtensionManifest {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { throw InstallError.notAnExtension }
        let manifest: ExtensionManifest
        do {
            manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(contentsOf: manifestURL))
        } catch {
            throw InstallError.unreadableManifest(error.localizedDescription)
        }
        let problems = manifest.validate()
        if !problems.isEmpty { throw InstallError.invalidManifest(problems) }
        let script = manifest.main ?? "main.js"
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(script).path) else {
            throw InstallError.missingScript(script)
        }
        return manifest
    }

    /// Rejects links and oversized contents inside an unpacked folder.
    static func checkContents(of folder: URL) throws {
        var count = 0
        var bytes = 0
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw InstallError.unsafeArchive("it contains a link (\(url.lastPathComponent)).") }
            count += 1
            bytes += values.fileSize ?? 0
            if count > maxFiles || bytes > maxBytes { throw InstallError.tooLarge }
        }
    }

    // MARK: Install

    /// Installs from a folder or a `.zip`. Returns the manifest of what was installed.
    /// `reserved` lists identifiers that belong to built-in extensions.
    @discardableResult
    public static func install(from source: URL, into directory: URL, reserved: Set<String> = []) throws -> ExtensionManifest {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("fluence-install-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let staged: URL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw InstallError.notAnExtension }
        if isDirectory.boolValue {
            staged = work.appendingPathComponent("pkg")
            try fm.copyItem(at: source, to: staged)
        } else {
            staged = try unpack(zip: source, in: work)
        }
        try checkContents(of: staged)
        let manifest = try validate(folder: staged)
        if reserved.contains(manifest.id) { throw InstallError.alreadyBuiltIn(manifest.id) }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(manifest.id)
        let backup = work.appendingPathComponent("previous")
        let hadPrevious = fm.fileExists(atPath: destination.path)
        if hadPrevious { try fm.moveItem(at: destination, to: backup) }
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            if hadPrevious { try? fm.moveItem(at: backup, to: destination) }
            throw error
        }
        record(InstalledExtension(id: manifest.id, version: manifest.displayVersion, source: isDirectory.boolValue ? "folder" : "zip"), in: directory)
        return manifest
    }

    /// Removes an installed extension and forgets where it came from.
    public static func uninstall(id: String, from directory: URL) throws {
        let folder = directory.appendingPathComponent(id)
        guard folder.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL else { return }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        var records = loadRecords(in: directory)
        records[id] = nil
        saveRecords(records, in: directory)
    }

    // MARK: Zip

    static func unpackForPreview(zip: URL, in work: URL) throws -> URL { try unpack(zip: zip, in: work) }

    private static func unpack(zip: URL, in work: URL) throws -> URL {
        // Look at every name before extracting anything.
        let names = try run("/usr/bin/unzip", ["-Z1", zip.path]).split(separator: "\n").map(String.init)
        guard !names.isEmpty else { throw InstallError.unzipFailed }
        if names.count > maxFiles { throw InstallError.tooLarge }
        for name in names {
            let parts = name.split(separator: "/", omittingEmptySubsequences: true)
            if name.hasPrefix("/") || name.contains("\\") || parts.contains("..") {
                throw InstallError.unsafeArchive("it contains a path that leaves the extension folder (\(name)).")
            }
        }
        // Refuse a decompression bomb before anything is written: `unzip -Zt` totals the uncompressed size from the index.
        let totals = try run("/usr/bin/unzip", ["-Zt", zip.path])
        if let range = totals.range(of: #"(\d+) bytes uncompressed"#, options: .regularExpression),
           let uncompressed = Int(totals[range].split(separator: " ")[0]), uncompressed > maxBytes {
            throw InstallError.tooLarge
        }
        let out = work.appendingPathComponent("unzipped")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        _ = try run("/usr/bin/unzip", ["-q", "-o", zip.path, "-x", "__MACOSX/*", "-d", out.path])

        // The manifest may sit at the top, or inside the single folder the zip was made from.
        if FileManager.default.fileExists(atPath: out.appendingPathComponent("manifest.json").path) { return out }
        let top = (try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        if top.count == 1, FileManager.default.fileExists(atPath: top[0].appendingPathComponent("manifest.json").path) { return top[0] }
        throw InstallError.notAnExtension
    }

    private static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do { try process.run() } catch { throw InstallError.unzipFailed }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw InstallError.unzipFailed }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Records of what was installed

    public static func loadRecords(in directory: URL) -> [String: InstalledExtension] {
        let url = directory.appendingPathComponent(recordsName)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: InstalledExtension].self, from: Data(contentsOf: url))) ?? [:]
    }

    static func saveRecords(_ records: [String: InstalledExtension], in directory: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(records).write(to: directory.appendingPathComponent(recordsName), options: .atomic)
    }

    /// Notes how an extension was installed. The registry install path records itself as "registry".
    public static func record(_ entry: InstalledExtension, in directory: URL) {
        var records = loadRecords(in: directory)
        records[entry.id] = entry
        saveRecords(records, in: directory)
    }
}

/// Creates the starting files for a new extension.
public enum ExtensionScaffold {
    /// Makes `<directory>/<id>/` with a manifest, a working script and a README. Returns the folder.
    @discardableResult
    public static func create(named name: String, author: String = "", in directory: URL) throws -> URL {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        let base = slug.isEmpty ? "my-extension" : slug
        var id = "local." + base
        var folder = directory.appendingPathComponent(id)
        var counter = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            id = "local.\(base)-\(counter)"
            folder = directory.appendingPathComponent(id)
            counter += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let manifest = ExtensionManifest(
            id: id, name: title.isEmpty ? "My Extension" : title, version: "0.1.0", author: author.isEmpty ? nil : author,
            summary: "Describe what this extension does", icon: "puzzlepiece.extension",
            keywords: ["example"], permissions: ["clipboard.write"],
            commands: [ExtensionCommand(id: "greet", name: title.isEmpty ? "My Extension" : title, summary: "Say hello and copy it")]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("manifest.json"))
        try script.write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        try readme(title: manifest.name).write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        return folder
    }

    static let script = """
    // run(query, command) is called as the user types. Return a plain object; the launcher draws it.
    //   query   the text typed after opening the command
    //   command the id of the command from manifest.json ("greet" here)
    // You can also return a Promise (or write `async function run`) to wait for fetch() results.
    //
    // Available: console.log, clipboard.readText()/writeText() (permission clipboard.*),
    // storage.get/set/remove/keys (permission "storage"), fetch(url) (permission "network").
    // Edit this file and save: the launcher reloads it by itself.
    function run(query, command) {
      const name = query.trim() || "world";
      const greeting = "Hello, " + name + "!";
      return {
        title: "Press return to copy",
        items: [
          { id: "greeting", title: greeting, subtitle: "Copy this greeting", icon: "hand.wave",
            action: { type: "copy", text: greeting } },
          { id: "docs", title: "Extension documentation", icon: "book",
            action: { type: "open", url: "https://example.com/fluence-extensions" } },
        ],
      };
    }

    """

    static func readme(title: String) -> String {
        """
        # \(title)

        A Fluence Launcher extension. Edit `main.js`, save, and it reloads in the launcher.

        - `manifest.json` names the extension, its commands and the permissions it asks for.
        - `main.js` defines `run(query, command)`.

        Check it with `Scripts/fluence-ext validate .` and package it with `Scripts/fluence-ext pack .`.
        Full guide: docs/extensions.md.
        """
    }
}
