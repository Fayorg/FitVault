import BackupStores
import Foundation

public final class VaultLock: @unchecked Sendable {
    let paths: Paths
    private let mutex = NSLock()
    private var held: VaultKey?

    init(paths: Paths) {
        self.paths = paths
    }

    public var isOn: Bool {
        mutex.withLock { held != nil } || FileManager.default.fileExists(atPath: paths.lockFile.path)
    }

    public var isLocked: Bool {
        mutex.withLock { held == nil } && FileManager.default.fileExists(atPath: paths.lockFile.path)
    }

    func key() throws -> VaultKey? {
        if let held = mutex.withLock({ held }) {
            return held
        }
        guard FileManager.default.fileExists(atPath: paths.lockFile.path) else {
            return nil
        }
        throw VaultLockError.locked
    }

    func hold(_ key: VaultKey?) {
        mutex.withLock { held = key }
    }

    public func unlock(reason: String, using presence: any PresenceGuard = SecureEnclaveGuard()) async throws {
        let file = try VaultLockFile.load(from: paths.lockFile)
        guard let lock = file.presence else {
            throw VaultLockError.wrongMac
        }
        hold(try file.checked(await presence.unwrap(lock, reason: reason)))
    }

    public func unlock(with unlock: BackupUnlock, using presence: any PresenceGuard = SecureEnclaveGuard()) throws {
        var file = try VaultLockFile.load(from: paths.lockFile)
        let key = try file.open(unlock)
        if presence.isAvailable {
            file.presence = try presence.wrap(key)
            try file.save(to: paths.lockFile)
        }
        hold(key)
    }

    func setRecovery(_ backupKey: BackupKey, header: BackupKeyHeader) throws {
        guard let key = try key() else {
            return
        }
        var file = try VaultLockFile.load(from: paths.lockFile)
        file.recovery = try VaultLockFile.recovery(key, backupKey: backupKey, header: header)
        try file.save(to: paths.lockFile)
    }
}

struct NoSecrets: SecretStore {
    func read(_ account: String) throws -> String? {
        nil
    }

    func write(_ value: String, account: String, label: String) throws {}

    func delete(_ account: String) throws {}

    func accounts(_ prefix: String) throws -> [String] {
        []
    }
}

struct VaultSecretStore: SecretStore {
    static let name = "secrets"
    private static let mutex = NSLock()

    let lock: VaultLock
    let keychain: any SecretStore

    static func load(_ url: URL, key: VaultKey) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return [:]
        }
        return try JSONDecoder().decode([String: String].self, from: Sealed.read(url, name: name, key: key))
    }

    static func save(_ values: [String: String], to url: URL, key: VaultKey) throws {
        try Sealed.write(JSONEncoder().encode(values), to: url, name: name, key: key)
    }

    private func change(_ key: VaultKey, _ body: (inout [String: String]) -> Void) throws {
        try Self.mutex.withLock {
            var values = try Self.load(lock.paths.sealedSecrets, key: key)
            body(&values)
            try Self.save(values, to: lock.paths.sealedSecrets, key: key)
        }
    }

    func read(_ account: String) throws -> String? {
        guard let key = try lock.key() else {
            return try keychain.read(account)
        }
        return try Self.mutex.withLock { try Self.load(lock.paths.sealedSecrets, key: key)[account] }
    }

    func write(_ value: String, account: String, label: String) throws {
        guard let key = try lock.key() else {
            return try keychain.write(value, account: account, label: label)
        }
        try change(key) { $0[account] = value }
    }

    func delete(_ account: String) throws {
        guard let key = try lock.key() else {
            return try keychain.delete(account)
        }
        try change(key) { $0[account] = nil }
    }

    func accounts(_ prefix: String) throws -> [String] {
        guard let key = try lock.key() else {
            return try keychain.accounts(prefix)
        }
        return try Self.mutex.withLock { try Self.load(lock.paths.sealedSecrets, key: key).keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }
}
