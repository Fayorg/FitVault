import BackupStores
import Foundation
import GarminPersonalAPI
import Security

public enum Keychain {
    public static let service = Paths.bundleIdentifier
    public static let apiKeyAccount = "garmin-personal-api-key"
    static let apiKeyLabel = "FitVault Garmin Personal API key"

    public static func read(account: String, service: String = Keychain.service) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError(status: status)
        }
        return String(data: data, encoding: .utf8)
    }

    public static func write(
        _ value: String,
        account: String,
        service: String = Keychain.service,
        label: String = "FitVault Garmin Personal API key",
        accessible: CFString = kSecAttrAccessibleAfterFirstUnlock
    ) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            item[kSecAttrAccessible as String] = accessible
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError(status: addStatus)
            }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public static func accounts(prefix: String, service: String = Keychain.service) throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw KeychainError(status: status)
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.filter { $0.hasPrefix(prefix) }.sorted()
    }

    public static func delete(account: String, service: String = Keychain.service) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

public struct KeychainError: Error, LocalizedError, CustomStringConvertible {
    public let status: OSStatus

    public var errorDescription: String? {
        description
    }

    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain error \(status): \(message)"
    }
}

public enum APIKeySource: String, Sendable {
    case explicitFile = "key file"
    case environment = "GARMIN_PERSONAL_API_KEY"
    case keychain = "Keychain"
    case vault = "locked vault"
    case garminConfigFile = "~/.config/garmin/connect-personal-api-key"
}

public struct APIKeyResolver: Sendable {
    public var explicitFile: URL?
    let secrets: any SecretStore
    let isLocked: Bool

    init(explicitFile: URL? = nil, secrets: any SecretStore, isLocked: Bool = false) {
        self.explicitFile = explicitFile
        self.secrets = secrets
        self.isLocked = isLocked
    }

    public var providers: [(APIKeySource, any APIKeyProvider)] {
        guard !isLocked else {
            return [(.vault, VaultAPIKeyProvider(secrets: secrets))]
        }
        var list: [(APIKeySource, any APIKeyProvider)] = [
            (.environment, EnvironmentAPIKeyProvider()),
            (.keychain, VaultAPIKeyProvider(secrets: secrets)),
            (.garminConfigFile, FileAPIKeyProvider()),
        ]
        if let explicitFile {
            list.insert((.explicitFile, FileAPIKeyProvider(url: explicitFile)), at: 0)
        }
        return list
    }

    public var provider: any APIKeyProvider {
        ChainedAPIKeyProvider(providers.map(\.1))
    }

    public func resolvedSource() async -> APIKeySource? {
        for (source, provider) in providers {
            if let key = try? await provider.apiKey(), !key.isEmpty {
                return source
            }
        }
        return nil
    }
}
