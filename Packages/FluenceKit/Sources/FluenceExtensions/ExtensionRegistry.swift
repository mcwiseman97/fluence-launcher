import CryptoKit
import Foundation

/// One extension listed in a registry.
public struct RegistryEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var author: String?
    public var summary: String?
    public var icon: String?
    /// What the package will ask for. Shown to the user before installing, and checked against the package.
    public var permissions: [String]?
    /// A package address, absolute or relative to the index.
    public var downloadURL: String
    /// Lowercase hex SHA-256 of the package file.
    public var sha256: String
    public var size: Int?
    public var homepage: String?
    public var minAppVersion: String?

    public init(id: String, name: String, version: String, author: String? = nil, summary: String? = nil, icon: String? = nil,
                permissions: [String]? = nil, downloadURL: String, sha256: String, size: Int? = nil, homepage: String? = nil,
                minAppVersion: String? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.summary = summary
        self.icon = icon
        self.permissions = permissions
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.size = size
        self.homepage = homepage
        self.minAppVersion = minAppVersion
    }

    public var declaredPermissions: Set<ExtensionPermission> {
        Set((permissions ?? []).compactMap(ExtensionPermission.init(rawValue:)))
    }
}

/// The JSON file a registry serves. See docs/extensions.md.
public struct RegistryIndex: Codable, Hashable, Sendable {
    public static let supportedSchema = 1
    public var schemaVersion: Int
    public var name: String?
    public var extensions: [RegistryEntry]

    public init(schemaVersion: Int = RegistryIndex.supportedSchema, name: String? = nil, extensions: [RegistryEntry]) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.extensions = extensions
    }
}

public enum RegistryError: LocalizedError, Equatable {
    case unsafeAddress(String)
    case badIndex(String)
    case unsupportedSchema(Int)
    case download(String)
    case checksumMismatch
    case tooLarge
    case appTooOld(needs: String)
    case packageMismatch(String)
    case notInIndex(String)
    case untrusted(String)

    public var errorDescription: String? {
        switch self {
        case .unsafeAddress(let reason): reason
        case .badIndex(let reason): "The registry's index couldn't be read: \(reason)"
        case .unsupportedSchema(let version): "The registry uses format \(version), which this version of Fluence Launcher doesn't understand."
        case .download(let reason): "Download failed: \(reason)"
        case .checksumMismatch: "The downloaded file doesn't match the checksum in the registry, so it was discarded."
        case .tooLarge: "The package is larger than 20 MB."
        case .appTooOld(let needs): "This extension needs Fluence Launcher \(needs) or newer."
        case .packageMismatch(let reason): "The package doesn't match its registry listing: \(reason)"
        case .notInIndex(let id): "“\(id)” isn't in the registry."
        case .untrusted(let reason): reason
        }
    }
}

public enum UpdateStatus: Equatable, Sendable {
    case notInstalled
    case upToDate
    case updateAvailable(installed: String)
    case needsNewerApp(String)
}

/// Reads a registry and downloads checked packages from it. Pure networking and hashing: it installs nothing.
public struct RegistryClient: Sendable {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    /// Web addresses must be https. http is only for a registry on this Mac while developing, and file
    /// addresses are for registries on disk.
    public static func checkAddress(_ url: URL) throws {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host()?.lowercased() ?? ""
        let local = host == "localhost" || host == "127.0.0.1" || host == "::1"
        switch scheme {
        case "https", "file": return
        case "http" where local: return
        default: throw RegistryError.unsafeAddress("Registry and package addresses must be https. (http works only for localhost.)")
        }
    }

    /// A registry's index and who signed it.
    public struct VerifiedIndex: Sendable {
        public var index: RegistryIndex
        /// The trusted publisher that signed it, or nil for an unsigned registry the policy allowed.
        public var signer: TrustedKey?
    }

    public func fetchIndex(from url: URL) async throws -> RegistryIndex {
        try await fetchVerifiedIndex(from: url, policy: .unsignedAllowed).index
    }

    /// Reads the index and its detached signature (`<index>.sig`), and checks them against `policy` before
    /// trusting any of the contents.
    public func fetchVerifiedIndex(from url: URL, policy: TrustPolicy) async throws -> VerifiedIndex {
        try Self.checkAddress(url)
        let data = try await load(url, required: true) ?? Data()
        let signatureURL = url.appendingPathExtension("sig")
        let signatureData = try await load(signatureURL, required: false)
        let signer: TrustedKey?
        do { signer = try RegistrySigning.verify(indexData: data, signatureData: signatureData, policy: policy) } catch {
            throw RegistryError.untrusted(error.localizedDescription)
        }
        let index: RegistryIndex
        do { index = try JSONDecoder().decode(RegistryIndex.self, from: data) } catch {
            throw RegistryError.badIndex(error.localizedDescription)
        }
        guard index.schemaVersion == RegistryIndex.supportedSchema else { throw RegistryError.unsupportedSchema(index.schemaVersion) }
        return VerifiedIndex(index: index, signer: signer)
    }

    private func load(_ url: URL, required: Bool) async throws -> Data? {
        do {
            if url.isFileURL { return try Data(contentsOf: url) }
            let (body, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                if !required { return nil }
                throw RegistryError.download("the server answered \(http.statusCode).")
            }
            return body
        } catch let error as RegistryError {
            throw error
        } catch {
            if !required { return nil }
            throw RegistryError.download(error.localizedDescription)
        }
    }

    /// Where a package lives, resolving a relative `downloadURL` against the index address.
    public static func packageURL(for entry: RegistryEntry, index: URL) -> URL? {
        URL(string: entry.downloadURL, relativeTo: index)?.absoluteURL
    }

    /// Downloads the package for `entry`, checks its size and SHA-256, and returns a temporary file.
    /// The file is deleted if the check fails.
    public func download(_ entry: RegistryEntry, indexURL: URL) async throws -> URL {
        guard let source = Self.packageURL(for: entry, index: indexURL) else {
            throw RegistryError.download("“\(entry.downloadURL)” isn't an address.")
        }
        try Self.checkAddress(source)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("fluence-pkg-" + UUID().uuidString + ".zip")
        do {
            if source.isFileURL {
                try FileManager.default.copyItem(at: source, to: temp)
            } else {
                let (file, response) = try await session.download(from: source)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: file)
                    throw RegistryError.download("the server answered \(http.statusCode).")
                }
                try FileManager.default.moveItem(at: file, to: temp)
            }
        } catch let error as RegistryError {
            throw error
        } catch {
            throw RegistryError.download(error.localizedDescription)
        }
        do {
            let size = (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > ExtensionInstaller.maxBytes { throw RegistryError.tooLarge }
            guard try Self.sha256(of: temp) == entry.sha256.lowercased() else { throw RegistryError.checksumMismatch }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        return temp
    }

    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Checks a package against its listing, then installs it. `appVersion` is this app's own version.
    @discardableResult
    public static func install(package: URL, for entry: RegistryEntry, into directory: URL, appVersion: SemanticVersion?,
                               reserved: Set<String> = []) throws -> ExtensionManifest {
        if let needs = entry.minAppVersion, let required = SemanticVersion(needs), let appVersion, appVersion < required {
            throw RegistryError.appTooOld(needs: needs)
        }
        // Look inside before installing: the package must be what the listing said it is.
        let preview = try ExtensionInstaller.preview(zip: package)
        if preview.id != entry.id { throw RegistryError.packageMismatch("it is “\(preview.id)”, not “\(entry.id)”.") }
        if preview.displayVersion != entry.version {
            throw RegistryError.packageMismatch("it is version \(preview.displayVersion), the listing says \(entry.version).")
        }
        let extra = preview.requestedPermissions.subtracting(entry.declaredPermissions)
        if !extra.isEmpty {
            throw RegistryError.packageMismatch("it asks for permissions the listing doesn't show (" + extra.map(\.rawValue).sorted().joined(separator: ", ") + ").")
        }
        let manifest = try ExtensionInstaller.install(from: package, into: directory, reserved: reserved)
        ExtensionInstaller.record(InstalledExtension(id: manifest.id, version: manifest.displayVersion, source: "registry"), in: directory)
        return manifest
    }

    public static func status(of entry: RegistryEntry, installedVersion: String?, appVersion: SemanticVersion?) -> UpdateStatus {
        if let needs = entry.minAppVersion, let required = SemanticVersion(needs), let appVersion, appVersion < required {
            return .needsNewerApp(needs)
        }
        guard let installedVersion else { return .notInstalled }
        guard let installed = SemanticVersion(installedVersion), let offered = SemanticVersion(entry.version) else { return .upToDate }
        return offered > installed ? .updateAvailable(installed: installedVersion) : .upToDate
    }

    /// Permissions an update asks for that the installed version didn't have.
    public static func newPermissions(in entry: RegistryEntry, comparedTo installed: ExtensionManifest?) -> Set<ExtensionPermission> {
        guard let installed else { return entry.declaredPermissions }
        return entry.declaredPermissions.subtracting(installed.requestedPermissions)
    }
}

extension ExtensionInstaller {
    /// Reads a zip's manifest without installing it.
    public static func preview(zip: URL) throws -> ExtensionManifest {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("fluence-preview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let folder = try unpackForPreview(zip: zip, in: work)
        try checkContents(of: folder)
        return try validate(folder: folder)
    }
}
