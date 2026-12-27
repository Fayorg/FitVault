import BackupStores
import CryptoKit
import Foundation
import GarminConnectWeb
import GRDB
@testable import FitVaultCore

struct FakePresence: PresenceGuard {
    let key = P256.KeyAgreement.PrivateKey()
    let allowed = Locked(true)
    let reasons = Locked<[String]>([])
    var isAvailable = true

    func wrap(_ key: VaultKey) throws -> PresenceLock {
        try PresenceWrapping.wrap(key, for: self.key.publicKey, blob: Data())
    }

    func unwrap(_ lock: PresenceLock, reason: String) async throws -> VaultKey {
        reasons.withValue { $0.append(reason) }
        guard allowed.current else {
            throw VaultLockError.cancelled
        }
        do {
            return try PresenceWrapping.unwrap(lock) { try key.sharedSecretFromKeyAgreement(with: $0) }
        } catch {
            throw VaultLockError.touchIDChanged
        }
    }
}

struct FakePINGuard: PINGuard {
    var isAvailable = true

    func makeKey() throws -> Data {
        P256.KeyAgreement.PrivateKey().rawRepresentation
    }

    func agreement(_ key: Data) throws -> Agreement {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: key)
        return { try key.sharedSecretFromKeyAgreement(with: $0) }
    }
}

struct LockBench {
    static let secretTexts = ["Rice", "activity file 7", "made-up-garmin-key", "made-up-password", "syncIntervalHours"]

    let bench: BackupBench
    let presence = FakePresence()
    let backupKey = BackupKey.random()
    let passphrase = "correct horse battery"
    let keyFile: URL

    init(mac: String = "Test Mac") async throws {
        bench = try BackupBench(mac: mac)
        keyFile = bench.paths.root.deletingLastPathComponent().appendingPathComponent("key-\(UUID().uuidString)")
        try await bench.seed()
        try bench.encryption.turnOn(backupKey, password: .password(passphrase))
        try bench.keychain.write("made-up-garmin-key", account: Keychain.apiKeyAccount, label: "")
        try bench.addRemote()
        try bench.keychain.write("made-up-password", account: "backup-place-nas", label: "")
        try bench.vault.updateSettings { $0.askBeforeAI = false }
    }

    var paths: Paths { bench.paths }
    var vault: Vault { bench.vault }

    var guards: LockGuards {
        LockGuards(presence: presence, pin: FakePINGuard())
    }

    var setup: LockSetup {
        LockSetup(password: .password(passphrase), touchID: true)
    }

    var lockSwitch: LockSwitch {
        lockSwitch(guards)
    }

    var encryption: BackupEncryption {
        BackupEncryption(vault: vault, secrets: vault.secrets, guards: guards, iterations: BackupBench.testIterations)
    }

    func lockSwitch(_ guards: LockGuards) -> LockSwitch {
        LockSwitch(vault: vault, guards: guards, keyFile: keyFile, iterations: BackupBench.testIterations)
    }

    func turnOn(_ setup: LockSetup? = nil) async throws -> AppDatabase {
        try await lockSwitch.turnOn(setup ?? self.setup, database: bench.database)
        return try vault.openDatabase()
    }

    func restarted() -> Vault {
        Vault(paths: paths, keychain: bench.keychain, connectWebStore: vault.unlockedConnectWebStore)
    }

    func runner(_ database: AppDatabase) -> BackupRunner {
        let clock = bench.clock
        return BackupRunner(vault: vault, database: database, secrets: vault.secrets, connector: bench.connector, mac: bench.mac, timeZone: BackupBench.utc, clock: { clock.current })
    }

    static func readable(in folder: URL, texts: [String] = secretTexts) throws -> [String] {
        let manager = FileManager.default
        var found: [String] = []
        for case let file as URL in manager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init() {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                continue
            }
            let data = try Data(contentsOf: file)
            for text in texts + ["SQLite format 3"] where data.range(of: Data(text.utf8)) != nil {
                found.append("\(file.lastPathComponent): \(text)")
            }
        }
        return found.sorted()
    }

    static func rows(_ database: AppDatabase) async throws -> [String] {
        try await database.writer.read { db in
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            return try tables.flatMap { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier)").map { "\(table) \($0)" }
            }
        }
    }
}
