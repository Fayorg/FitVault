import Foundation
import GarminPersonalAPI
import Security

public enum Keychain {
    public static let service = Paths.bundleIdentifier
    public static let apiKeyAccount = "garmin-personal-api-key"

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

public struct KeychainAPIKeyProvider: APIKeyProvider {
    public init() {}

    public func apiKey() async throws -> String? {
        guard let value = try Keychain.read(account: Keychain.apiKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else {
            return nil
        }
        return value
    }
}

public enum APIKeySource: String, Sendable {
    case explicitFile = "key file"
    case environment = "GARMIN_PERSONAL_API_KEY"
    case keychain = "Keychain"
    case garminConfigFile = "~/.config/garmin/connect-personal-api-key"
}

public struct APIKeyResolver: Sendable {
    public var explicitFile: URL?
    public var includeKeychain: Bool

    public init(explicitFile: URL? = nil, includeKeychain: Bool = true) {
        self.explicitFile = explicitFile
        self.includeKeychain = includeKeychain
    }

    public var providers: [(APIKeySource, any APIKeyProvider)] {
        var list: [(APIKeySource, any APIKeyProvider)] = []
        if let explicitFile {
            list.append((.explicitFile, FileAPIKeyProvider(url: explicitFile)))
        }
        list.append((.environment, EnvironmentAPIKeyProvider()))
        if includeKeychain {
            list.append((.keychain, KeychainAPIKeyProvider()))
        }
        list.append((.garminConfigFile, FileAPIKeyProvider()))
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
