import Foundation
import Observation

/// Discovers extensions on disk and runs each one in its own isolated runtime.
///
/// An extension is a folder containing `manifest.json` and a script that
/// defines a global `run(query)` function returning an `ExtensionResponse`.
@MainActor
@Observable
public final class ExtensionManager {
    public private(set) var extensions: [ExtensionManifest] = []
    public private(set) var loadErrors: [String: String] = [:]
    /// The folder each loaded extension came from.
    public private(set) var folders: [String: URL] = [:]
    /// Changes whenever extensions are (re)loaded, so open screens know to ask again.
    public private(set) var generation = 0

    @ObservationIgnored private var runtimes: [String: ExtensionRuntime] = [:]
    @ObservationIgnored private let host: ExtensionHost

    public init(host: ExtensionHost) {
        self.host = host
    }

    /// Loads every extension folder found directly inside `directories`,
    /// replacing whatever was loaded before. A broken extension is recorded in
    /// `loadErrors` and skipped; it never prevents the others from loading.
    public func reload(from directories: [URL]) async {
        var loaded: [String: ExtensionRuntime] = [:]
        var errors: [String: String] = [:]
        var origins: [String: URL] = [:]

        for directory in directories {
            let folders = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
            )) ?? []
            for folder in folders.sorted(by: { $0.path < $1.path }) {
                let manifestURL = folder.appendingPathComponent("manifest.json")
                guard FileManager.default.fileExists(atPath: manifestURL.path) else { continue }
                do {
                    let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(contentsOf: manifestURL))
                    let problems = manifest.validate()
                    if !problems.isEmpty { throw ExtensionError.invalidManifest(problems) }
                    let scriptURL = folder.appendingPathComponent(manifest.main ?? "main.js")
                    // Keep the script inside its own folder.
                    guard scriptURL.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/"),
                          let source = try? String(contentsOf: scriptURL, encoding: .utf8)
                    else { throw ExtensionError.scriptUnreadable(scriptURL.path) }

                    let runtime = ExtensionRuntime(manifest: manifest, host: host)
                    try await runtime.load(source: source, sourceURL: scriptURL)
                    loaded[manifest.id] = runtime
                    origins[manifest.id] = folder
                } catch {
                    errors[folder.lastPathComponent] = error.localizedDescription
                }
            }
        }

        runtimes = loaded
        loadErrors = errors
        folders = origins
        generation += 1
        extensions = loaded.values.map(\.manifest).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Loads a single extension from source, without touching the disk.
    public func load(_ manifest: ExtensionManifest, source: String) async throws {
        let runtime = ExtensionRuntime(manifest: manifest, host: host)
        try await runtime.load(source: source)
        runtimes[manifest.id] = runtime
        extensions.removeAll { $0.id == manifest.id }
        extensions.append(manifest)
        generation += 1
    }

    /// Drops the extension's virtual machine, releasing all of its memory.
    public func unload(_ id: String) {
        runtimes[id] = nil
        extensions.removeAll { $0.id == id }
        generation += 1
    }

    /// Runs one of an extension's commands.
    public func run(_ id: String, query: String, command: String = ExtensionCommand.defaultID) async throws -> ExtensionResponse {
        guard let runtime = runtimes[id] else { throw ExtensionError.unknownExtension(id) }
        return try await runtime.run(query: query, command: command)
    }

    /// The permissions an extension is actually running with.
    public func activePermissions(of id: String) -> Set<ExtensionPermission> { runtimes[id]?.permissions ?? [] }

    /// Removes an extension's saved data (the extension's folder is removed separately).
    public func clearData(of id: String) { runtimes[id]?.clearStorage() }
}
