import CryptoKit
import Foundation
import Testing
@testable import FluenceExtensions

struct SigningTests {
    let publisher = Curve25519.Signing.PrivateKey()
    let other = Curve25519.Signing.PrivateKey()
    let index = Data(#"{"schemaVersion":1,"name":"T","extensions":[]}"#.utf8)

    func trusted(_ key: Curve25519.Signing.PrivateKey, name: String = "Publisher", revoked: Bool = false) -> TrustedKey {
        TrustedKey(name: name, publicKey: key.publicKey.rawRepresentation.base64EncodedString(), revoked: revoked)
    }

    @Test func validSignatureIsAccepted() throws {
        let sig = try RegistrySigning.sign(indexData: index, with: publisher)
        let signer = try RegistrySigning.verify(indexData: index, signatureData: sig, policy: TrustPolicy(keys: [trusted(publisher)]))
        #expect(signer?.name == "Publisher")
    }

    @Test func tamperedIndexIsRefused() throws {
        let sig = try RegistrySigning.sign(indexData: index, with: publisher)
        let altered = Data(#"{"schemaVersion":1,"name":"Evil","extensions":[]}"#.utf8)
        #expect(throws: SigningError.badSignature(signer: "Publisher")) {
            try RegistrySigning.verify(indexData: altered, signatureData: sig, policy: TrustPolicy(keys: [trusted(publisher)]))
        }
    }

    @Test func wrongOrUnknownKeyIsRefused() throws {
        let sigFromOther = try RegistrySigning.sign(indexData: index, with: other)
        let policy = TrustPolicy(keys: [trusted(publisher)])
        let otherID = TrustedKey.keyID(for: other.publicKey.rawRepresentation)
        #expect(throws: SigningError.unknownKey(otherID)) { try RegistrySigning.verify(indexData: index, signatureData: sigFromOther, policy: policy) }
        // A signature that claims the trusted key's id but was made with a different key.
        var forged = try JSONDecoder().decode(IndexSignature.self, from: sigFromOther)
        forged.keyID = trusted(publisher).id
        let forgedData = try JSONEncoder().encode(forged)
        #expect(throws: SigningError.badSignature(signer: "Publisher")) { try RegistrySigning.verify(indexData: index, signatureData: forgedData, policy: policy) }
    }

    @Test func revokedKeyIsRefusedEvenWithAValidSignature() throws {
        let sig = try RegistrySigning.sign(indexData: index, with: publisher)
        #expect(throws: SigningError.revokedKey(name: "Publisher")) {
            try RegistrySigning.verify(indexData: index, signatureData: sig, policy: TrustPolicy(keys: [trusted(publisher, revoked: true)]))
        }
    }

    @Test func unsignedAndMalformedAreHandled() throws {
        #expect(throws: SigningError.unsigned) { try RegistrySigning.verify(indexData: index, signatureData: nil, policy: TrustPolicy(keys: [trusted(publisher)])) }
        #expect(try RegistrySigning.verify(indexData: index, signatureData: nil, policy: .unsignedAllowed) == nil)
        #expect(throws: SigningError.malformed) { try RegistrySigning.verify(indexData: index, signatureData: Data("nope".utf8), policy: TrustPolicy(keys: [trusted(publisher)])) }
    }

    @Test func keyRotationAndRevocationMerge() throws {
        let oldKey = trusted(publisher, name: "Old")
        let newKey = trusted(other, name: "New")
        // Rotation: both are accepted while the old key is being phased out.
        let both = TrustPolicy.merge(bundled: [oldKey, newKey], user: [], allowUnsigned: false)
        let oldSig = try RegistrySigning.sign(indexData: index, with: publisher)
        let newSig = try RegistrySigning.sign(indexData: index, with: other)
        #expect(try RegistrySigning.verify(indexData: index, signatureData: oldSig, policy: both)?.name == "Old")
        #expect(try RegistrySigning.verify(indexData: index, signatureData: newSig, policy: both)?.name == "New")
        // The user's own list revokes the old key; revocation in either list wins.
        var revokedOld = oldKey; revokedOld.revoked = true
        let after = TrustPolicy.merge(bundled: [oldKey, newKey], user: [revokedOld], allowUnsigned: false)
        #expect(throws: SigningError.revokedKey(name: "Old")) { try RegistrySigning.verify(indexData: index, signatureData: oldSig, policy: after) }
        #expect(try RegistrySigning.verify(indexData: index, signatureData: newSig, policy: after)?.name == "New")
    }

    @Test func registryClientVerifiesFilesEndToEnd() async throws {
        let dir = try tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("index.json")
        try index.write(to: indexURL)
        let policy = TrustPolicy(keys: [trusted(publisher)])
        // No signature file.
        await #expect(throws: RegistryError.self) { try await RegistryClient().fetchVerifiedIndex(from: indexURL, policy: policy) }
        // Valid signature.
        try RegistrySigning.sign(indexData: index, with: publisher).write(to: dir.appendingPathComponent("index.json.sig"))
        let verified = try await RegistryClient().fetchVerifiedIndex(from: indexURL, policy: policy)
        #expect(verified.signer?.name == "Publisher")
        // The index is edited after signing.
        try Data(#"{"schemaVersion":1,"name":"Changed","extensions":[]}"#.utf8).write(to: indexURL)
        do { _ = try await RegistryClient().fetchVerifiedIndex(from: indexURL, policy: policy); Issue.record("expected refusal") } catch {
            #expect(error.localizedDescription.contains("doesn't match"))
        }
    }
}
