import BackupStores
import Darwin
import Foundation
import GarminPersonalAPI
import GRDB

public struct LockSetup: Sendable {
    public var password: LockPassword
    public var newKey: BackupKey?
    public var touchID: Bool

    public init(password: LockPassword, newKey: BackupKey? = nil, touchID: Bool = false) {
        self.password = password
        self.newKey = newKey
        self.touchID = touchID
    }
}

public struct LockSwitch: Sendable {
    public enum Step: Sendable, Hashable {
        case confirming
        case activityFiles(done: Int, total: Int)
        case database
        case finishing
    }

    enum Target: String, Codable {
        case locked
        case unlocked
    }

    struct Marker: Codable {
        var target: Target
    }

    static let marker = "ready.json"

    let vault: Vault
    let guards: LockGuards
    let keyFile: URL
    let iterations: Int

    public init(vault: Vault, guards: LockGuards = LockGuards(), keyFile: URL = FileAPIKeyProvider.defaultURL) {
        self.init(vault: vault, guards: guards, keyFile: keyFile, iterations: BackupKeyHeader.iterations)
    }

    init(vault: Vault, guards: LockGuards, keyFile: URL, iterations: Int) {
        self.vault = vault
        self.guards = guards
        self.keyFile = keyFile
        self.iterations = iterations
    }

    private var paths: Paths { vault.paths }
    private var staging: Paths { Paths(root: vault.paths.lockSwitch) }

    public func turnOn(_ setup: LockSetup, database: AppDatabase, onStep: @escaping @Sendable (Step) -> Void = { _ in }) async throws {
        let running = try takeLocks()
        defer { withExtendedLifetime(running) {} }
        let key = try await stageLocked(setup, database, onStep)
        onStep(.finishing)
        try? database.writer.close()
        try Self.finishPending(paths)
        vault.lock.hold(key)
        await removeReadableSecrets()
    }

    func stageLocked(_ setup: LockSetup, _ database: AppDatabase, _ onStep: @escaping @Sendable (Step) -> Void = { _ in }) async throws -> VaultKey {
        guard !vault.lock.isOn else {
            throw VaultLockError.alreadyOn
        }
        var settings = try vault.loadSettings()
        let backupKey = try setup.newKey ?? BackupEncryption(vault: vault).currentKey()
        onStep(.confirming)
        let iterations = iterations
        let header = try await Task.detached(priority: .userInitiated) {
            try backupKey.header(for: setup.password, iterations: iterations)
        }.value
        let key = VaultKey.random()
        let presence = setup.touchID ? try await VaultLock.tested(key, guards.presence, reason: "unlock FitVault with your fingerprint") : nil
        try prepareStaging()
        var pin: PINLock?
        do {
            if case .pin(let digits) = setup.password {
                pin = try await makePIN(digits, for: key)
            }
            try VaultLockFile(key: key, presence: presence, pin: pin, backupKey: backupKey, header: header).save(to: staging.lockFile)
            settings.setBackupEncryption(header)
            settings.backupPlaces = settings.backupPlaces.map {
                var place = $0
                place.encrypted = true
                return place
            }
            if !settings.askBeforeAI || settings.aiAskingSince == nil {
                settings.askBeforeAI = true
                settings.aiAskingSince = Date()
            }
            try settings.save(sealed: staging.sealedSettings, key: key)
            var secrets = try await readableSecrets(settings)
            secrets[BackupKeyring.account(backupKey.id)] = BackupKeyring.text(backupKey)
            try VaultSecretStore.save(secrets, to: staging.sealedSecrets, key: key)
            guard try VaultSecretStore.load(staging.sealedSecrets, key: key) == secrets else {
                throw VaultLockError.notTheSame("the saved passwords differ")
            }
            try copyActivityFiles(onStep) { id, data in
                try Sealed.write(data, to: staging.activityFile(id: id), name: ActivityFiles.name(id), key: key)
                return try Sealed.read(staging.activityFile(id: id), name: ActivityFiles.name(id), key: key)
            }
            copyUpgradeCopies(from: nil, to: key)
            onStep(.database)
            try await commit(database, to: key, target: .locked)
        } catch {
            discardUnfinished()
            pin?.discard(vault.keychain)
            throw error
        }
        return key
    }

    private func makePIN(_ pin: String, for key: VaultKey) async throws -> PINLock {
        let keychain = vault.keychain
        let guardian = guards.pin
        return try await Task.detached(priority: .userInitiated) {
            try PINLock.make(pin, for: key, keychain: keychain, using: guardian)
        }.value
    }

    public func turnOff(_ way: VaultUnlock, database: AppDatabase, onStep: @escaping @Sendable (Step) -> Void = { _ in }) async throws {
        let file = try VaultLockFile.load(from: paths.lockFile)
        let running = try takeLocks()
        defer { withExtendedLifetime(running) {} }
        onStep(.confirming)
        let key = try await file.open(way, keychain: vault.keychain, using: guards)
        try prepareStaging()
        do {
            try vault.loadSettings().save(to: staging.settings)
            try copyActivityFiles(onStep) { id, data in
                try PrivateFile.write(data, to: staging.activityFile(id: id))
                return try Data(contentsOf: staging.activityFile(id: id))
            }
            copyUpgradeCopies(from: key, to: nil)
            try await returnSecrets(key)
            onStep(.database)
            try await commit(database, to: nil, target: .unlocked)
        } catch {
            discardUnfinished()
            throw error
        }
        onStep(.finishing)
        try? database.writer.close()
        vault.lock.hold(nil)
        try Self.finishPending(paths)
        file.pin?.discard(vault.keychain)
    }

    private func takeLocks() throws -> [SyncLock] {
        do {
            return [try SyncLock(url: paths.syncLock), try BackupLock.take(paths)]
        } catch SyncError.alreadyRunning {
            throw VaultLockError.busy
        } catch BackupError.busy {
            throw VaultLockError.busy
        }
    }

    private func prepareStaging() throws {
        try? FileManager.default.removeItem(at: staging.root)
        try staging.prepare()
    }

    private func discardUnfinished() {
        if !FileManager.default.fileExists(atPath: staging.root.appendingPathComponent(Self.marker).path) {
            try? FileManager.default.removeItem(at: staging.root)
        }
    }

    private func copyActivityFiles(_ onStep: (Step) -> Void, _ copy: (Int, Data) throws -> Data) throws {
        let files = vault.activityFiles
        let ids = files.ids
        for (index, id) in ids.enumerated() {
            try Task.checkCancellation()
            onStep(.activityFiles(done: index, total: ids.count))
            let data = try files.read(id)
            guard try copy(id, data) == data else {
                throw VaultLockError.notTheSame("activity file \(id) differs")
            }
        }
    }

    private func copyUpgradeCopies(from old: VaultKey?, to new: VaultKey?) {
        let target = UpgradeCopy.folder(for: staging.database)
        for copy in UpgradeCopy.copies(in: UpgradeCopy.folder(for: paths.database)) {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = target.appendingPathComponent(copy.lastPathComponent)
            do {
                let queue = try DatabaseQueue(path: copy.path, configuration: Configuration(key: old))
                defer { try? queue.close() }
                try queue.writeWithoutTransaction { db in
                    try db.copyEverything(to: file.path, key: new) { _, _ in }
                }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } catch {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func commit(_ database: AppDatabase, to key: VaultKey?, target: Target) async throws {
        let file = staging.database
        let marker = staging.root.appendingPathComponent(Self.marker)
        try await database.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA fullfsync = ON")
            defer { try? db.execute(sql: "PRAGMA fullfsync = OFF") }
            var version: Int?
            try db.copyEverything(to: file.path, key: key, while: .immediate) { db, copy in
                if let difference = try db.firstDifference(from: copy) {
                    throw VaultLockError.notTheSame(difference)
                }
                version = try Int.fetchOne(db, sql: "PRAGMA main.data_version")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try Task.checkCancellation()
            try db.inTransaction(.immediate) {
                guard try Int.fetchOne(db, sql: "PRAGMA main.data_version") == version else {
                    throw VaultLockError.busy
                }
                try Self.flush(file)
                try PrivateFile.write(JSONEncoder().encode(Marker(target: target)), to: marker)
                try Self.flush(marker)
                return .rollback
            }
        }
    }

    private static func flush(_ file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 {
            try handle.synchronize()
        }
    }

    public static func isPending(_ paths: Paths) -> Bool {
        FileManager.default.fileExists(atPath: paths.lockSwitch.appendingPathComponent(marker).path)
    }

    @discardableResult
    public static func finishPending(_ paths: Paths) throws -> Bool {
        let manager = FileManager.default
        let staging = Paths(root: paths.lockSwitch)
        guard manager.fileExists(atPath: staging.root.path) else {
            return false
        }
        guard let data = try? Data(contentsOf: staging.root.appendingPathComponent(marker)), let ready = try? JSONDecoder().decode(Marker.self, from: data) else {
            try manager.removeItem(at: staging.root)
            return false
        }
        if ready.target == .locked {
            try move(staging.lockFile, to: paths.lockFile)
            try move(staging.sealedSettings, to: paths.sealedSettings)
            try move(staging.sealedSecrets, to: paths.sealedSecrets)
        } else {
            try move(staging.settings, to: paths.settings)
        }
        if manager.fileExists(atPath: staging.database.path) {
            for suffix in ["-wal", "-shm", "-journal"] {
                try remove(URL(fileURLWithPath: paths.database.path + suffix))
            }
            try move(staging.database, to: paths.database)
        }
        for (from, to) in [(staging.activities, paths.activities), (UpgradeCopy.folder(for: staging.database), UpgradeCopy.folder(for: paths.database))] {
            for name in (try? manager.contentsOfDirectory(atPath: from.path)) ?? [] {
                try move(from.appendingPathComponent(name), to: to.appendingPathComponent(name))
            }
        }
        if ready.target == .locked {
            for file in [paths.settings, paths.tokenCache, paths.apiKeyFile] {
                try remove(file)
            }
        } else {
            for file in [paths.lockFile, paths.sealedSettings, paths.sealedSecrets] {
                try remove(file)
            }
        }
        try manager.removeItem(at: staging.root)
        return true
    }

    private static func move(_ file: URL, to target: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return
        }
        guard rename(file.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path, NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno))])
        }
    }

    private static func remove(_ file: URL) throws {
        guard unlink(file.path) == 0 || errno == ENOENT else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
    }

    private func backupAccounts(_ settings: Settings) throws -> Set<String> {
        Set(try vault.keychain.accounts(BackupKeyring.prefix)).union(settings.backupPlaces.map(\.secretAccount))
    }

    private func readableSecrets(_ settings: Settings) async throws -> [String: String] {
        var secrets: [String: String] = [:]
        for account in try backupAccounts(settings).union([Keychain.apiKeyAccount]) {
            secrets[account] = try vault.keychain.read(account)
        }
        if secrets[Keychain.apiKeyAccount] == nil {
            secrets[Keychain.apiKeyAccount] = try await FileAPIKeyProvider(url: keyFile).apiKey()
        }
        if let session = try await vault.unlockedConnectWebStore.load() {
            secrets[KeychainConnectWebSessionStore.account] = String(decoding: try session.encoded(), as: UTF8.self)
        }
        return secrets
    }

    private func returnSecrets(_ key: VaultKey) async throws {
        for (account, value) in try VaultSecretStore.load(paths.sealedSecrets, key: key) where account != LockedTokenStore.account && account != KeychainConnectWebSessionStore.account {
            let label = account == Keychain.apiKeyAccount ? Keychain.apiKeyLabel : "FitVault backups"
            try vault.keychain.write(value, account: account, label: label)
            guard try vault.keychain.read(account) == value else {
                throw VaultLockError.notTheSame("a password couldn't be saved in the Keychain")
            }
        }
        if let session = try await vault.connectWebStore.load() {
            try await vault.unlockedConnectWebStore.save(session)
        }
    }

    public func removeReadableSecrets() async {
        guard vault.lock.isOn, let settings = try? vault.loadSettings(), let accounts = try? backupAccounts(settings) else {
            return
        }
        for account in accounts.union([Keychain.apiKeyAccount]) {
            try? vault.keychain.delete(account)
        }
        try? await vault.unlockedConnectWebStore.clear()
    }
}

public struct ReadableCopies: Sendable, Hashable {
    public var garminKeyFile: URL?
    public var backups = 0
    public var folders: [URL] = []
    public var exports = 0

    public init() {}

    public var isEmpty: Bool {
        garminKeyFile == nil && backups == 0 && folders.isEmpty && exports == 0
    }

    public static func find(_ vault: Vault, keyFile: URL = FileAPIKeyProvider.defaultURL) async -> ReadableCopies {
        let manager = FileManager.default
        var copies = ReadableCopies()
        if manager.fileExists(atPath: keyFile.path) {
            copies.garminKeyFile = keyFile
        }
        if let place = try? vault.loadSettings().backupPlace(BackupPlace.thisMacID) {
            copies.backups = ((try? await BackupPlaces(vault: vault).backups(in: place)) ?? []).filter { !$0.isEncrypted }.count
        }
        let contents = (try? manager.contentsOfDirectory(at: vault.paths.root, includingPropertiesForKeys: nil)) ?? []
        copies.folders = contents.filter { $0.lastPathComponent.hasPrefix(RestoreManager.damagedPrefix) }
        copies.exports = ((try? manager.contentsOfDirectory(atPath: vault.paths.exports.path)) ?? []).filter { !$0.hasPrefix(".") }.count
        return copies
    }
}
