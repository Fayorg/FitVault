import BackupStores
import Foundation

public final class VaultLock: @unchecked Sendable {
    let paths: Paths
    let keychain: any SecretStore
    private let mutex = NSLock()
    private var held: VaultKey?

    init(paths: Paths, keychain: any SecretStore) {
        self.paths = paths
        self.keychain = keychain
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

    public var method: LockMethod? {
        try? VaultLockFile.load(from: paths.lockFile).method
    }

    public func unlock(_ way: VaultUnlock, using guards: LockGuards = LockGuards()) async throws {
        var file = try VaultLockFile.load(from: paths.lockFile)
        let key = try await file.open(way, keychain: keychain, using: guards)
        if case .touchID = way {
            return hold(key)
        }
        if file.presence != nil, guards.presence.isAvailable, let renewed = try? guards.presence.wrap(key) {
            file.presence = renewed
            try? file.save(to: paths.lockFile)
        }
        hold(key)
    }

    public func check(_ way: VaultUnlock, using guards: LockGuards = LockGuards()) async throws {
        _ = try await VaultLockFile.load(from: paths.lockFile).open(way, keychain: keychain, using: guards)
    }

    public func setTouchID(_ isOn: Bool, using guards: LockGuards = LockGuards()) async throws {
        guard let key = try key() else {
            throw VaultLockError.noTouchID
        }
        var presence: PresenceLock?
        if isOn {
            presence = try await Self.tested(key, guards.presence, reason: "unlock FitVault with your fingerprint")
        }
        var file = try VaultLockFile.load(from: paths.lockFile)
        file.presence = presence
        try file.save(to: paths.lockFile)
    }

    static func tested(_ key: VaultKey, _ presence: any PresenceGuard, reason: String) async throws -> PresenceLock {
        guard presence.isAvailable else {
            throw VaultLockError.noTouchID
        }
        let lock = try presence.wrap(key)
        guard try await presence.unwrap(lock, reason: reason) == key else {
            throw VaultLockError.touchIDChanged
        }
        return lock
    }

    func setPassword(_ password: LockPassword, backupKey: BackupKey, header: BackupKeyHeader, using guards: LockGuards) throws {
        guard let key = try key() else {
            return
        }
        var file = try VaultLockFile.load(from: paths.lockFile)
        let old = file.pin
        file.pin = nil
        if case .pin(let digits) = password {
            file.pin = try PINLock.make(digits, for: key, keychain: keychain, using: guards.pin)
        }
        do {
            file.recovery = try VaultLockFile.recovery(key, backupKey: backupKey, header: header)
            try file.save(to: paths.lockFile)
        } catch {
            file.pin?.discard(keychain)
            throw error
        }
        old?.discard(keychain)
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
