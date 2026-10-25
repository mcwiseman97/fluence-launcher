import Foundation
import Security

/// Where API keys live. Keys are never written to files, defaults or logs.
public protocol SecretStore: Sendable {
    func secret(for account: String) -> String?
    /// Whether a key exists, without reading it (reading can prompt for Keychain access).
    func hasSecret(for account: String) -> Bool
    func setSecret(_ value: String?, for account: String) throws
}

public struct KeychainError: LocalizedError, Sendable {
    public let status: OSStatus
    public var errorDescription: String? { "The Keychain refused the change (\(status))." }
}

/// The macOS login Keychain, as generic passwords under one service name.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public init(service: String = "com.mcwiseman.FluenceLauncher.ai") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func secret(for account: String) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func hasSecret(for account: String) -> Bool {
        var request = query(account)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(request as CFDictionary, nil) == errSecSuccess
    }

    public func setSecret(_ value: String?, for account: String) throws {
        let base = query(account)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { throw KeychainError(status: status) }
    }
}

/// For tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func secret(for account: String) -> String? { lock.withLock { values[account] } }
    public func hasSecret(for account: String) -> Bool { secret(for: account) != nil }
    public func setSecret(_ value: String?, for account: String) throws {
        lock.withLock { values[account] = (value?.isEmpty ?? true) ? nil : value }
    }
}
