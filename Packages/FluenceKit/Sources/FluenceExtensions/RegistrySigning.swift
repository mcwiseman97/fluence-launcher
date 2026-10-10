import CryptoKit
import Foundation

/// A publisher key the app trusts to sign registries.
public struct TrustedKey: Codable, Hashable, Identifiable, Sendable {
    /// First 8 bytes of the SHA-256 of the raw public key, in hex.
    public var id: String
    public var name: String
    /// Raw 32-byte Ed25519 public key, base64.
    public var publicKey: String
    /// A revoked key's signatures are refused, even on registries signed before it was revoked.
    public var revoked: Bool
    public var note: String?

    public init(id: String? = nil, name: String, publicKey: String, revoked: Bool = false, note: String? = nil) {
        self.id = id ?? ((Data(base64Encoded: publicKey)).map(TrustedKey.keyID(for:)) ?? "invalid")
        self.name = name
        self.publicKey = publicKey
        self.revoked = revoked
        self.note = note
    }

    public static func keyID(for rawPublicKey: Data) -> String {
        SHA256.hash(data: rawPublicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// The list of trusted keys and whether unsigned registries are allowed.
public struct TrustPolicy: Sendable {
    public var keys: [TrustedKey]
    /// For registry developers only: accept an index with no signature.
    public var allowUnsigned: Bool

    public init(keys: [TrustedKey], allowUnsigned: Bool = false) {
        self.keys = keys
        self.allowUnsigned = allowUnsigned
    }

    public static let unsignedAllowed = TrustPolicy(keys: [], allowUnsigned: true)

    /// Combines the keys shipped with the app and the user's own. A key marked revoked in either list is revoked.
    public static func merge(bundled: [TrustedKey], user: [TrustedKey], allowUnsigned: Bool) -> TrustPolicy {
        var byID: [String: TrustedKey] = [:]
        for key in bundled + user {
            if var existing = byID[key.id] {
                existing.revoked = existing.revoked || key.revoked
                byID[key.id] = existing
            } else {
                byID[key.id] = key
            }
        }
        return TrustPolicy(keys: byID.values.sorted { $0.name < $1.name }, allowUnsigned: allowUnsigned)
    }
}

/// The detached signature file served beside an index (`index.json.sig`).
public struct IndexSignature: Codable, Hashable, Sendable {
    public var algorithm: String
    public var keyID: String
    /// Base64 Ed25519 signature over the exact bytes of the index file.
    public var signature: String

    public init(keyID: String, signature: Data) {
        algorithm = "ed25519"
        self.keyID = keyID
        self.signature = signature.base64EncodedString()
    }
}

public enum SigningError: LocalizedError, Equatable {
    case unsigned
    case malformed
    case unknownKey(String)
    case revokedKey(name: String)
    case badSignature(signer: String)

    public var errorDescription: String? {
        switch self {
        case .unsigned: "This registry isn't signed, so it was refused. Only registries signed by a publisher you trust can be used."
        case .malformed: "The registry's signature file couldn't be read, so it was refused."
        case .unknownKey(let id): "This registry is signed by a key (\(id)) that isn't in your trusted publishers, so it was refused."
        case .revokedKey(let name): "This registry is signed by “\(name)”, whose key has been revoked, so it was refused."
        case .badSignature(let signer): "The registry's signature from “\(signer)” doesn't match its contents. It may have been altered, so it was refused."
        }
    }
}

public enum RegistrySigning {
    /// Checks `indexData` against its signature and the policy. Returns the trusted signer, or nil when the
    /// policy allows unsigned registries and there is no signature. Packages are covered because the signed
    /// index contains each package's SHA-256, which is checked on download.
    public static func verify(indexData: Data, signatureData: Data?, policy: TrustPolicy) throws -> TrustedKey? {
        guard let signatureData else {
            if policy.allowUnsigned { return nil }
            throw SigningError.unsigned
        }
        guard let signature = try? JSONDecoder().decode(IndexSignature.self, from: signatureData),
              signature.algorithm == "ed25519", let raw = Data(base64Encoded: signature.signature)
        else { throw SigningError.malformed }
        guard let key = policy.keys.first(where: { $0.id == signature.keyID }) else { throw SigningError.unknownKey(signature.keyID) }
        if key.revoked { throw SigningError.revokedKey(name: key.name) }
        guard let publicData = Data(base64Encoded: key.publicKey),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicData),
              publicKey.isValidSignature(raw, for: indexData)
        else { throw SigningError.badSignature(signer: key.name) }
        return key
    }

    /// Used by tests and tooling.
    public static func sign(indexData: Data, with privateKey: Curve25519.Signing.PrivateKey) throws -> Data {
        let keyID = TrustedKey.keyID(for: privateKey.publicKey.rawRepresentation)
        let signature = IndexSignature(keyID: keyID, signature: try privateKey.signature(for: indexData))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(signature)
    }
}
