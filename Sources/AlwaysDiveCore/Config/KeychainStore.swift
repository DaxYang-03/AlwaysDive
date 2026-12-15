import Foundation
import Security

/// Origin of a resolved secret value for Settings UI indicators.
public enum SecretSource: String, Sendable, Equatable {
    case keychain
    case environment
    case missing
}

public enum KeychainStoreError: Error, LocalizedError, Sendable, Equatable {
    case unhandledStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .unhandledStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))"
        case .encodingFailed:
            return "Failed to encode secret as UTF-8"
        }
    }
}

/// Secure macOS Keychain secret store with environment variable fallback for headless and CI runs.
public struct KeychainStore: SecretStoreProtocol, Sendable {
    public static let knownAccounts: [String] = [
        "OPENAI_API_KEY",
        "GEMINI_API_KEY",
        "TYPESAFE_API_KEY",
        "VOLCENGINE_API_KEY",
        "VOLCENGINE_APP_KEY",
        "VOLCENGINE_ACCESS_KEY",
        "DASHSCOPE_API_KEY",
        "MISTRAL_API_KEY",
        "CLOUDFLARE_AUTH_TOKEN",
        "CUSTOM_ASR_API_KEY",
        "CUSTOM_DECISION_API_KEY",
    ]

    public let service: String
    public let preferEnvironment: Bool
    public let environmentOnly: Bool
    private let environment: [String: String]

    public init(
        service: String = "com.alwaysdive.secrets",
        preferEnvironment: Bool = false,
        environmentOnly: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.service = service
        self.preferEnvironment = preferEnvironment
        self.environmentOnly = environmentOnly
        self.environment = environment
    }

    public func secret(for account: String) -> String? {
        if preferEnvironment || environmentOnly {
            if let envValue = environmentSecret(for: account) {
                return envValue
            }
            if environmentOnly {
                return nil
            }
            return readKeychainSecret(for: account)
        }

        if let keychainValue = readKeychainSecret(for: account) {
            return keychainValue
        }
        return environmentSecret(for: account)
    }

    public func source(for account: String) -> SecretSource {
        if preferEnvironment || environmentOnly {
            if environmentSecret(for: account) != nil {
                return .environment
            }
            if !environmentOnly && hasKeychainItem(for: account) {
                return .keychain
            }
            return .missing
        }

        if hasKeychainItem(for: account) {
            return .keychain
        }
        if environmentSecret(for: account) != nil {
            return .environment
        }
        return .missing
    }

    public func hasSecret(for account: String) -> Bool {
        source(for: account) != .missing
    }

    public func setSecret(_ value: String, for account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteSecret(for: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainStoreError.encodingFailed
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainStoreError.unhandledStatus(addStatus)
            }
            return
        }
        throw KeychainStoreError.unhandledStatus(updateStatus)
    }

    public func deleteSecret(for account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.unhandledStatus(status)
        }
    }

    private func environmentSecret(for account: String) -> String? {
        guard let raw = environment[account]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// Checks item existence via metadata attributes only (never requests kSecReturnData),
    /// avoiding Keychain ACL decryption prompts during diagnostics or Settings UI rendering.
    private func hasKeychainItem(for account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess
    }

    private func readKeychainSecret(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let decoded = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !decoded.isEmpty else {
            return nil
        }
        return decoded
    }
}

/// Thread-safe in-memory SecretStore implementation for isolated unit tests.
public final class InMemorySecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    public init(_ initial: [String: String] = [:]) {
        self.storage = initial
    }

    public func secret(for account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = storage[account]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func setSecret(_ value: String, for account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = trimmed
        }
    }

    public func deleteSecret(for account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }

    public func hasSecret(for account: String) -> Bool {
        secret(for: account) != nil
    }
}
