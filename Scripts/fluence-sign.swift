// Signs and checks Fluence Launcher registry indexes with Ed25519.
//
//   swift Scripts/fluence-sign.swift keygen <name>             writes <name>.private (keep secret) and prints the public key
//   swift Scripts/fluence-sign.swift sign <index.json> --key <file.private>      writes <index.json>.sig
//   swift Scripts/fluence-sign.swift verify <index.json> --trusted <TrustedKeys.json>
//
// The .sig file is JSON: {"algorithm":"ed25519","keyID":"…","signature":"<base64>"}, a signature over the exact
// bytes of the index file. Re-sign after every change to the index, even whitespace.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

func keyID(_ raw: Data) -> String { SHA256.hash(data: raw).prefix(8).map { String(format: "%02x", $0) }.joined() }

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: keygen <name> | sign <index> --key <file> | verify <index> --trusted <file>") }
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }

switch command {
case "keygen":
    guard args.count >= 2 else { fail("keygen <name>") }
    let key = Curve25519.Signing.PrivateKey()
    let path = args[1].hasSuffix(".private") ? args[1] : args[1] + ".private"
    if FileManager.default.fileExists(atPath: path) { fail("\(path) already exists; refusing to overwrite a key") }
    FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8), attributes: [.posixPermissions: 0o600])
    let publicKey = key.publicKey.rawRepresentation
    print("Wrote \(path) (keep it secret, never commit it)")
    print("Key ID:     \(keyID(publicKey))")
    print("Public key: \(publicKey.base64EncodedString())")
    print("Add to TrustedKeys.json: {\"id\":\"\(keyID(publicKey))\",\"name\":\"<publisher name>\",\"publicKey\":\"\(publicKey.base64EncodedString())\",\"revoked\":false}")
case "sign":
    guard args.count >= 2, let keyPath = option("--key") else { fail("sign <index.json> --key <file.private>") }
    guard let seed = (try? String(contentsOfFile: keyPath, encoding: .utf8)).flatMap({ Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { fail("couldn't read the private key at \(keyPath)") }
    guard let index = FileManager.default.contents(atPath: args[1]) else { fail("couldn't read \(args[1])") }
    let signature = try! key.signature(for: index)
    let out: [String: String] = ["algorithm": "ed25519", "keyID": keyID(key.publicKey.rawRepresentation), "signature": signature.base64EncodedString()]
    let data = try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: args[1] + ".sig"))
    print("Signed \(args[1]) → \(args[1]).sig (key \(keyID(key.publicKey.rawRepresentation)))")
case "verify":
    guard args.count >= 2, let trustedPath = option("--trusted") else { fail("verify <index.json> --trusted <TrustedKeys.json>") }
    guard let index = FileManager.default.contents(atPath: args[1]),
          let sigData = FileManager.default.contents(atPath: args[1] + ".sig"),
          let sig = try? JSONSerialization.jsonObject(with: sigData) as? [String: String],
          let id = sig["keyID"], let raw = sig["signature"].flatMap({ Data(base64Encoded: $0) }) else { fail("missing or unreadable index / .sig") }
    guard let trustedData = FileManager.default.contents(atPath: trustedPath),
          let list = try? JSONSerialization.jsonObject(with: trustedData) as? [String: Any],
          let keys = list["keys"] as? [[String: Any]],
          let entry = keys.first(where: { $0["id"] as? String == id }) else { fail("key \(id) isn't in \(trustedPath)") }
    if entry["revoked"] as? Bool == true { fail("key \(id) is revoked") }
    guard let pub = (entry["publicKey"] as? String).flatMap({ Data(base64Encoded: $0) }),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pub),
          publicKey.isValidSignature(raw, for: index) else { fail("signature does not match the index") }
    print("✓ \(args[1]) is signed by \(entry["name"] as? String ?? id)")
default:
    fail("unknown command \(command)")
}
