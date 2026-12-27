import BackupStores
import Foundation
import GarminConnectWeb
import GarminPersonalAPI

struct LockedConnectWebSessionStore: ConnectWebSessionStore {
    let lock: VaultLock
    let secrets: VaultSecretStore
    let unlocked: any ConnectWebSessionStore

    func load() async throws -> ConnectWebSession? {
        guard try lock.key() != nil else {
            return try await unlocked.load()
        }
        guard let value = try secrets.read(KeychainConnectWebSessionStore.account), !value.isEmpty else {
            return nil
        }
        return try ConnectWebSession.decode(Data(value.utf8))
    }

    func save(_ session: ConnectWebSession) async throws {
        guard try lock.key() != nil else {
            return try await unlocked.save(session)
        }
        try secrets.write(String(decoding: session.encoded(), as: UTF8.self), account: KeychainConnectWebSessionStore.account, label: KeychainConnectWebSessionStore.label)
    }

    func clear() async throws {
        guard try lock.key() != nil else {
            return try await unlocked.clear()
        }
        try secrets.delete(KeychainConnectWebSessionStore.account)
    }
}

struct LockedTokenStore: TokenStore {
    static let account = "garmin-personal-api-token"

    let lock: VaultLock
    let secrets: VaultSecretStore
    let unlocked: any TokenStore

    func load() async -> AccessToken? {
        guard lock.isOn else {
            return await unlocked.load()
        }
        guard let value = try? secrets.read(Self.account) else {
            return nil
        }
        return try? JSONDecoder().decode(AccessToken.self, from: Data(value.utf8))
    }

    func save(_ token: AccessToken) async {
        guard lock.isOn else {
            return await unlocked.save(token)
        }
        guard let data = try? JSONEncoder().encode(token) else {
            return
        }
        try? secrets.write(String(decoding: data, as: UTF8.self), account: Self.account, label: "FitVault Garmin access token")
    }

    func clear() async {
        guard lock.isOn else {
            return await unlocked.clear()
        }
        try? secrets.delete(Self.account)
    }
}

struct VaultAPIKeyProvider: APIKeyProvider {
    let secrets: any SecretStore

    func apiKey() async throws -> String? {
        guard let value = try secrets.read(Keychain.apiKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
