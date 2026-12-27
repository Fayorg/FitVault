import BackupStores
import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Vault lock")
struct VaultLockTests {
    @Test("Locking leaves nothing readable in the vault folder or the Keychain, and keeps everything")
    func turnOn() async throws {
        let bench = try await LockBench()
        try Data("token".utf8).write(to: bench.paths.tokenCache)
        #expect(!(try LockBench.readable(in: bench.paths.root).isEmpty))
        let before = try await LockBench.rows(bench.bench.database)

        let database = try await bench.turnOn()

        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        #expect(bench.bench.keychain.accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: bench.paths.tokenCache.path))
        #expect(!FileManager.default.fileExists(atPath: bench.paths.settings.path))
        #expect(!FileManager.default.fileExists(atPath: bench.paths.lockSwitch.path))
        #expect(try await LockBench.rows(database) == before)
        #expect(try bench.vault.activityFiles.read(7) == Data("activity file 7".utf8))
        #expect(try await bench.vault.keyResolver().providers.first?.1.apiKey() == "made-up-garmin-key")
        #expect(try bench.vault.secrets.read("backup-place-nas") == "made-up-password")
        let settings = try bench.vault.loadSettings()
        #expect(settings.askBeforeAI)
        #expect(settings.aiAskingSince != nil)
        #expect(settings.backupPlaces.count == 2)
        #expect(settings.backupPlaces.allSatisfy { $0.encrypted })
        #expect(settings.historyStart == CalendarDate("2026-01-01"))
        #expect(bench.presence.reasons.current == ["unlock FitVault with your fingerprint"])
    }

    @Test("Another program can't read a locked vault")
    func locked() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        let other = bench.restarted()
        #expect(other.lock.isOn)
        #expect(other.lock.isLocked)
        #expect(throws: VaultLockError.locked) { try other.loadSettings() }
        #expect(throws: VaultLockError.locked) { try other.save(Settings()) }
        #expect(throws: VaultLockError.locked) { try other.openDatabase() }
        #expect(throws: VaultLockError.locked) { try other.openReadOnlyDatabase() }
        #expect(throws: VaultLockError.locked) { try other.secrets.read(Keychain.apiKeyAccount) }
        #expect(throws: VaultLockError.locked) { try other.activityFiles.read(7) }
        #expect(throws: (any Error).self) { try AppDatabase.open(at: bench.paths.database) }
        await #expect(throws: VaultLockError.locked) { try await other.connectWebStore.load() }
    }

    @Test("Touch ID, the recovery words and the password each open it after a restart")
    func unlock() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()

        let touched = bench.restarted()
        try await touched.lock.unlock(.touchID("open"), using: bench.guards)
        #expect(!touched.lock.isLocked)
        #expect(try await touched.openDatabase().writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 1)

        let words = bench.restarted()
        try await words.lock.unlock(.words(bench.backupKey.words), using: bench.guards)
        #expect(try words.activityFiles.read(8) == Data("activity file 8".utf8))

        let password = bench.restarted()
        #expect(password.lock.method == LockMethod(kind: .password, touchID: true))
        try await password.lock.unlock(.password(bench.passphrase), using: bench.guards)
        #expect(try password.loadSettings().askBeforeAI)
    }

    @Test("Wrong words, a wrong password or no touch leave it locked")
    func staysLocked() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        let vault = bench.restarted()
        await #expect(throws: VaultLockError.wrongWords) { try await vault.lock.unlock(.words(BackupKey.random().words), using: bench.guards) }
        await #expect(throws: VaultLockError.wrongPassword) { try await vault.lock.unlock(.password("not the password"), using: bench.guards) }
        bench.presence.allowed.withValue { $0 = false }
        await #expect(throws: VaultLockError.cancelled) { try await vault.lock.unlock(.touchID("open"), using: bench.guards) }
        await #expect(throws: VaultLockError.touchIDChanged) { try await vault.lock.unlock(.touchID("open"), using: LockGuards(presence: FakePresence(), pin: FakePINGuard())) }
        #expect(vault.lock.isLocked)
    }

    @Test("The password or recovery words set up Touch ID again after new fingerprints or on a new Mac")
    func newMac() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        for way in [VaultUnlock.words(bench.backupKey.words), .password(bench.passphrase)] {
            let mac = LockGuards(presence: FakePresence(), pin: FakePINGuard())
            await #expect(throws: VaultLockError.touchIDChanged) { try await bench.restarted().lock.unlock(.touchID("open"), using: mac) }
            try await bench.restarted().lock.unlock(way, using: mac)
            let later = bench.restarted()
            try await later.lock.unlock(.touchID("open"), using: mac)
            #expect(try later.loadSettings().historyStart != nil)
        }
    }

    @Test("Turning the lock off gives everything back")
    func turnOff() async throws {
        let bench = try await LockBench()
        let before = try await LockBench.rows(bench.bench.database)
        let secrets = bench.bench.keychain.accounts
        let database = try await bench.turnOn()
        try bench.vault.secrets.write("new-password", account: "backup-place-nas", label: "")
        try bench.vault.activityFiles.write(Data("activity file 9".utf8), id: 9)

        try await bench.lockSwitch.turnOff(.touchID("turn off"), database: database)

        #expect(!bench.vault.lock.isOn)
        #expect(bench.bench.keychain.accounts == secrets)
        #expect(try bench.bench.keychain.read("backup-place-nas") == "new-password")
        #expect(try bench.bench.keychain.read(Keychain.apiKeyAccount) == "made-up-garmin-key")
        for file in [bench.paths.lockFile, bench.paths.sealedSettings, bench.paths.sealedSecrets, bench.paths.lockSwitch] {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        #expect(try Data(contentsOf: bench.paths.activityFile(id: 9)) == Data("activity file 9".utf8))
        #expect(try await LockBench.rows(AppDatabase.open(at: bench.paths.database)) == before)
        #expect(try Settings.load(from: bench.paths.settings).backupPlaces.count == 2)
    }

    @Test("Refusing Touch ID changes nothing, on or off")
    func refused() async throws {
        let bench = try await LockBench()
        bench.presence.allowed.withValue { $0 = false }
        await #expect(throws: VaultLockError.cancelled) { try await bench.lockSwitch.turnOn(bench.setup, database: bench.bench.database) }
        #expect(!bench.vault.lock.isOn)
        #expect(try await bench.bench.count("meal_log") == 1)
        #expect(!FileManager.default.fileExists(atPath: bench.paths.lockSwitch.path))

        bench.presence.allowed.withValue { $0 = true }
        let database = try await bench.turnOn()
        bench.presence.allowed.withValue { $0 = false }
        await #expect(throws: VaultLockError.cancelled) { try await bench.lockSwitch.turnOff(.touchID("turn off"), database: database) }
        #expect(bench.vault.lock.isOn)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
    }

    @Test("It can't be locked without recovery words, without Touch ID when that was chosen, twice, or during a sync")
    func notPossible() async throws {
        let bench = try await LockBench()
        do {
            let sync = try SyncLock(url: bench.paths.syncLock)
            defer { withExtendedLifetime(sync) {} }
            await #expect(throws: VaultLockError.busy) { try await bench.lockSwitch.turnOn(bench.setup, database: bench.bench.database) }
        }
        var none = FakePresence()
        none.isAvailable = false
        let unavailable = bench.lockSwitch(LockGuards(presence: none, pin: FakePINGuard()))
        await #expect(throws: VaultLockError.noTouchID) { try await unavailable.stageLocked(bench.setup, bench.bench.database) }

        let plain = try BackupBench()
        let noWords = LockSwitch(vault: plain.vault, guards: bench.guards, keyFile: bench.keyFile)
        await #expect(throws: BackupError.encryptionNotSetUp) { try await noWords.turnOn(bench.setup, database: plain.database) }

        let database = try AppDatabase.open(at: bench.paths.database)
        try await bench.lockSwitch.turnOn(bench.setup, database: bench.bench.database)
        await #expect(throws: VaultLockError.alreadyOn) { try await bench.lockSwitch.stageLocked(bench.setup, database) }
    }

    @Test("Stopping before the new copy is ready keeps the old vault")
    func interruptedEarly() async throws {
        let bench = try await LockBench()
        _ = try await bench.lockSwitch.stageLocked(bench.setup, bench.bench.database)
        try FileManager.default.removeItem(at: bench.paths.lockSwitch.appendingPathComponent(LockSwitch.marker))
        #expect(try !LockSwitch.finishPending(bench.paths))
        let vault = bench.restarted()
        #expect(!vault.lock.isOn)
        #expect(try await vault.openDatabase().writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 1)
        #expect(!FileManager.default.fileExists(atPath: bench.paths.lockSwitch.path))
    }

    @Test("Stopping halfway through the swap is finished at the next start", arguments: 0..<4)
    func interruptedLate(moved: Int) async throws {
        let bench = try await LockBench()
        let before = try await LockBench.rows(bench.bench.database)
        _ = try await bench.lockSwitch.stageLocked(bench.setup, bench.bench.database)
        try bench.bench.database.writer.close()
        let staging = Paths(root: bench.paths.lockSwitch)
        let moves = [(staging.lockFile, bench.paths.lockFile), (staging.sealedSettings, bench.paths.sealedSettings), (staging.database, bench.paths.database)]
        for (from, to) in moves.prefix(moved) {
            for suffix in to == bench.paths.database ? ["-wal", "-shm"] : [] {
                try? FileManager.default.removeItem(atPath: to.path + suffix)
            }
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: from, to: to)
        }

        #expect(LockSwitch.isPending(bench.paths))
        #expect(try LockSwitch.finishPending(bench.paths))
        #expect(!LockSwitch.isPending(bench.paths))
        #expect(try !LockSwitch.finishPending(bench.paths))
        let vault = bench.restarted()
        try await vault.lock.unlock(.touchID("open"), using: bench.guards)
        #expect(try await LockBench.rows(vault.openDatabase()) == before)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        #expect(!bench.bench.keychain.accounts.isEmpty)
        await LockSwitch(vault: vault, guards: bench.guards, keyFile: bench.keyFile).removeReadableSecrets()
        #expect(bench.bench.keychain.accounts.isEmpty)
        #expect(try vault.secrets.read(Keychain.apiKeyAccount) == "made-up-garmin-key")
    }

    @Test("A change made by another program while locking stops it")
    func changedMeanwhile() async throws {
        let bench = try await LockBench()
        let other = try AppDatabase.open(at: bench.paths.database)
        let lockSwitch = bench.lockSwitch
        let changed = Locked(false)
        let task = Task {
            while !Task.isCancelled {
                try? await other.writer.write { db in
                    try db.execute(sql: "INSERT INTO note (date, text, created_at) VALUES ('2026-12-01', 'late', '2026-12-01T00:00:00Z')")
                }
                changed.withValue { $0 = true }
                await Task.yield()
            }
        }
        var locked = false
        do {
            _ = try await lockSwitch.stageLocked(bench.setup, bench.bench.database)
            locked = true
        } catch VaultLockError.busy {
        }
        task.cancel()
        _ = await task.value
        #expect(changed.current)
        if locked {
            try other.writer.close()
            try bench.bench.database.writer.close()
            #expect(try LockSwitch.finishPending(bench.paths))
        } else {
            #expect(!FileManager.default.fileExists(atPath: bench.paths.lockSwitch.path))
            #expect(!bench.vault.lock.isOn)
        }
    }

    @Test("A new password and new recovery words open the locked vault too")
    func newWords() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        try bench.encryption.change(.password("another password"))
        let first = bench.restarted()
        await #expect(throws: VaultLockError.wrongPassword) { try await first.lock.unlock(.password(bench.passphrase), using: bench.guards) }
        try await first.lock.unlock(.password("another password"), using: bench.guards)

        let fresh = BackupKey.random()
        try bench.encryption.turnOn(fresh, password: .password("a third password"))
        let second = bench.restarted()
        await #expect(throws: VaultLockError.wrongWords) { try await second.lock.unlock(.words(bench.backupKey.words), using: bench.guards) }
        try await second.lock.unlock(.words(fresh.words), using: bench.guards)
        #expect(try second.secrets.accounts(BackupKeyring.prefix).count == 3)
    }

    @Test("The web sign-in, the access token and the key file move into the vault")
    func signIns() async throws {
        let bench = try await LockBench()
        try bench.bench.keychain.delete(Keychain.apiKeyAccount)
        try Data("key-from-file\n".utf8).write(to: bench.keyFile)
        defer { try? FileManager.default.removeItem(at: bench.keyFile) }
        let session = ConnectWebAccountTests.session()
        try await bench.vault.connectWebStore.save(session)
        #expect(await ReadableCopies.find(bench.vault, keyFile: bench.keyFile).garminKeyFile == bench.keyFile)

        let database = try await bench.turnOn()
        #expect(try await bench.vault.unlockedConnectWebStore.load() == nil)
        #expect(try await bench.vault.connectWebStore.load() == session)
        #expect(try bench.vault.secrets.read(Keychain.apiKeyAccount) == "key-from-file")
        let tokens = LockedTokenStore(lock: bench.vault.lock, secrets: VaultSecretStore(lock: bench.vault.lock, keychain: bench.bench.keychain), unlocked: FileTokenStore(url: bench.paths.tokenCache))
        await tokens.save(AccessToken(value: "made-up-token", expiresAt: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(await tokens.load()?.value == "made-up-token")
        #expect(try LockBench.readable(in: bench.paths.root, texts: ["made-up-token"]).isEmpty)

        try await bench.lockSwitch.turnOff(.touchID("turn off"), database: database)
        #expect(try await bench.vault.unlockedConnectWebStore.load() == session)
        #expect(try bench.bench.keychain.read(LockedTokenStore.account) == nil)
    }

    @Test("Copies made before an upgrade are locked too")
    func upgradeCopies() async throws {
        let bench = try await LockBench()
        let folder = UpgradeCopy.folder(for: bench.paths.database)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await bench.bench.database.writer.vacuum(into: folder.appendingPathComponent("fitvault-20261201-000000-000.sqlite").path)
        let database = try await bench.turnOn()
        #expect(UpgradeCopy.copies(in: folder).count == 1)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)

        try await database.writer.write { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = (SELECT MAX(identifier) FROM grdb_migrations)") }
        let newer = try #require(try UpgradeCopy.saveIfNeeded(database.writer, at: bench.paths.database))
        #expect(UpgradeCopy.copies(in: folder).count == 2)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        try await bench.lockSwitch.turnOff(.touchID("turn off"), database: database)
        let queue = try DatabaseQueue(path: newer.path)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 1)
    }

    @Test("Sealed files can't be changed, cut off or swapped")
    func sealed() throws {
        let key = VaultKey.random()
        let sealed = try Sealed.seal(Data("made up".utf8), name: "activity-1", key: key)
        #expect(Int64(sealed.count) == Int64(7) + Sealed.overhead)
        #expect(try Sealed.open(sealed, name: "activity-1", key: key) == Data("made up".utf8))
        #expect(throws: VaultLockError.self) { try Sealed.open(sealed, name: "activity-2", key: key) }
        #expect(throws: VaultLockError.self) { try Sealed.open(sealed, name: "activity-1", key: .random()) }
        #expect(throws: VaultLockError.self) { try Sealed.open(sealed.dropLast(), name: "activity-1", key: key) }
        var changed = sealed
        changed[changed.count - 20] ^= 1
        #expect(throws: VaultLockError.self) { try Sealed.open(changed, name: "activity-1", key: key) }
        #expect(throws: VaultLockError.self) { try Sealed.open(Data("plain".utf8), name: "activity-1", key: key) }
    }

    @Test("A lock from a newer FitVault asks for an update")
    func newer() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        try Data("{\"format\": 2}".utf8).write(to: bench.paths.lockFile)
        let vault = bench.restarted()
        await #expect(throws: VaultLockError.newerVersion) { try await vault.lock.unlock(.touchID("open"), using: bench.guards) }
    }

    @Test("A PIN opens the vault only with this Mac's Keychain and Secure Enclave")
    func pin() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn(LockSetup(password: .pin("4821")))
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        #expect(bench.bench.keychain.accounts.count == 1)
        let vault = bench.restarted()
        #expect(vault.lock.method == LockMethod(kind: .pin(digits: 4), touchID: false))
        await #expect(throws: VaultLockError.wrongPIN) { try await vault.lock.unlock(.password("4822"), using: bench.guards) }
        await #expect(throws: VaultLockError.noTouchID) { try await vault.lock.unlock(.touchID("open"), using: bench.guards) }
        #expect(vault.lock.isLocked)
        try await vault.lock.unlock(.password("4821"), using: bench.guards)
        #expect(try vault.activityFiles.read(7) == Data("activity file 7".utf8))

        let elsewhere = Vault(paths: bench.paths, keychain: MemorySecretStore(), connectWebStore: bench.vault.unlockedConnectWebStore)
        await #expect(throws: VaultLockError.pinUnavailable) { try await elsewhere.lock.unlock(.password("4821"), using: bench.guards) }
        try await elsewhere.lock.unlock(.words(bench.backupKey.words), using: bench.guards)
        #expect(try elsewhere.loadSettings().historyStart != nil)

        try await bench.lockSwitch.turnOff(.password("4821"), database: database)
        #expect(!bench.bench.keychain.accounts.contains { $0.hasPrefix(PINLock.prefix) })
        #expect(try bench.vault.loadSettings().backupEncryption?.hasPassword == false)
    }

    @Test("Changing between a password and a PIN keeps the vault open and removes the old one")
    func change() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn()
        try bench.encryption.change(.pin("482193"))
        #expect(bench.vault.lock.method == LockMethod(kind: .pin(digits: 6), touchID: true))
        await #expect(throws: VaultLockError.wrongPIN) { try await bench.restarted().lock.unlock(.password(bench.passphrase), using: bench.guards) }
        try await bench.restarted().lock.unlock(.password("482193"), using: bench.guards)
        try await bench.restarted().lock.unlock(.touchID("open"), using: bench.guards)

        try bench.encryption.change(.pin("7777"))
        #expect(bench.bench.keychain.accounts.count == 1)
        await #expect(throws: VaultLockError.wrongPIN) { try await bench.restarted().lock.unlock(.password("482193"), using: bench.guards) }

        try bench.encryption.change(.password("back to a password"))
        #expect(bench.bench.keychain.accounts.isEmpty)
        try await bench.restarted().lock.unlock(.password("back to a password"), using: bench.guards)
        #expect(try bench.vault.loadSettings().backupEncryption?.hasPassword == true)
        #expect(throws: VaultLockError.badPIN) { try bench.encryption.change(.pin("123")) }
        try await bench.restarted().lock.unlock(.password("back to a password"), using: bench.guards)
    }

    @Test("Touch ID can be turned on and off later")
    func touchID() async throws {
        let bench = try await LockBench()
        _ = try await bench.turnOn(LockSetup(password: .password(bench.passphrase)))
        #expect(bench.presence.reasons.current.isEmpty)
        bench.presence.allowed.withValue { $0 = false }
        await #expect(throws: VaultLockError.cancelled) { try await bench.vault.lock.setTouchID(true, using: bench.guards) }
        #expect(bench.vault.lock.method?.touchID == false)
        bench.presence.allowed.withValue { $0 = true }
        try await bench.vault.lock.setTouchID(true, using: bench.guards)
        try await bench.restarted().lock.unlock(.touchID("open"), using: bench.guards)
        try await bench.vault.lock.setTouchID(false, using: bench.guards)
        await #expect(throws: VaultLockError.noTouchID) { try await bench.restarted().lock.unlock(.touchID("open"), using: bench.guards) }
        try await bench.restarted().lock.unlock(.password(bench.passphrase), using: bench.guards)
    }

    @Test("A new vault gets its password, recovery words and lock in one step")
    func firstPassword() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        let key = BackupKey.random()
        let guards = LockGuards(presence: FakePresence(), pin: FakePINGuard())
        let lockSwitch = LockSwitch(vault: bench.vault, guards: guards, keyFile: bench.paths.root.appendingPathComponent("no-key"), iterations: BackupBench.testIterations)
        let bad = LockGuards(presence: FakePresence(), pin: FakePINGuard(isAvailable: false))
        await #expect(throws: VaultLockError.pinUnavailable) {
            try await LockSwitch(vault: bench.vault, guards: bad, keyFile: lockSwitch.keyFile, iterations: 1000).turnOn(LockSetup(password: .pin("4821"), newKey: key), database: bench.database)
        }
        #expect(!bench.vault.lock.isOn)
        #expect(bench.keychain.accounts.isEmpty)
        #expect(try bench.vault.loadSettings().backupEncryption == nil)

        try await lockSwitch.turnOn(LockSetup(password: .pin("4821"), newKey: key), database: bench.database)
        #expect(try BackupEncryption(vault: bench.vault).currentKey() == key)
        #expect(try bench.vault.loadSettings().recoveryWordsSavedAt != nil)
        #expect(bench.keychain.accounts.count == 1)
    }

    @Test("Without the lock, only a password can protect backups")
    func pinNeedsLock() throws {
        let bench = try BackupBench()
        #expect(throws: VaultLockError.pinNeedsLock) { try bench.encryption.turnOn(.random(), password: .pin("4821")) }
        #expect(LockPassword.isPIN("0000"))
        #expect(!LockPassword.isPIN("123"))
        #expect(!LockPassword.isPIN("1234567"))
        #expect(!LockPassword.isPIN("12a4"))
    }
}
