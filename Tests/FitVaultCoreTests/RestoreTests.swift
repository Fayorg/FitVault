import BackupStores
import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Restore")
struct RestoreTests {
    func logMeal(_ bench: BackupBench, _ text: String, at created: String) async throws {
        try await bench.database.writer.write {
            try $0.execute(sql: "INSERT INTO meal_log (date, description, kcal, created_at) VALUES ('2026-12-15', ?, 500, ?)", arguments: [text, created])
        }
    }

    func meals(_ database: AppDatabase) async throws -> [String] {
        try await database.writer.read { try String.fetchAll($0, sql: "SELECT description FROM meal_log ORDER BY id") }
    }

    @Test("A restore brings back data and files, keeps newer entries, and can be undone")
    func roundTrip() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        _ = try await bench.runner.run()
        let origin = try await bench.newest()

        bench.setToday("2026-12-16")
        try await logMeal(bench, "Soup", at: "2026-12-15T12:00:00Z")
        try await bench.database.writer.write { try $0.execute(sql: "DELETE FROM daily_summary WHERE date < '2026-12-10'") }
        try FileManager.default.removeItem(at: bench.paths.activityFile(id: 7))
        let second = try DatabaseQueue(path: bench.paths.database.path)
        #expect(try await second.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 5)

        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        let preview = try await bench.restorer.preview(opened, database: bench.database)
        #expect(preview.date == TestVault.noon("2026-12-14"))
        #expect(preview.mac == "Test Mac")
        #expect(preview.activities == 2)
        #expect(preview.activityFiles == 2)
        #expect(preview.logs.map(\.text) == ["1 meal"])
        #expect(preview.newerEntries.map(\.text) == ["1 meal"])

        let result = try await bench.restorer.restore(opened, from: origin, database: bench.database)
        #expect(result.keptEntries == 1)
        #expect(result.restoredFiles == 1)
        #expect(result.missingFiles == 0)
        #expect(result.canUndo)
        #expect(try await bench.count("daily_summary") == 20)
        #expect(try await second.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 20)
        #expect(try await meals(bench.database) == ["Rice", "Soup"])
        #expect(try Data(contentsOf: bench.paths.activityFile(id: 7)) == Data("activity file 7".utf8))
        #expect(try await bench.runner.run().outcomes.first?.heldBack == false)

        let undone = try await bench.restorer.undo(database: bench.database)
        #expect(!undone.canUndo)
        #expect(try await bench.count("daily_summary") == 5)
        #expect(try await meals(bench.database) == ["Rice", "Soup"])
        #expect(bench.restorer.undoInfo() == nil)
        await #expect(throws: BackupError.nothingToUndo) {
            _ = try await bench.restorer.undo(database: bench.database)
        }
    }

    @Test("A restore and its undo keep the current list of what AI apps read", arguments: [true, false])
    func readHistory(keepsNewerEntries: Bool) async throws {
        func add(_ app: String) async throws {
            try await bench.database.writer.write {
                try $0.execute(sql: "INSERT INTO ai_read (read_at, client, app, data, allowed) VALUES ('2026-12-14T08:00:00Z', 'a', ?, '[]', 'clicked')", arguments: [app])
            }
        }
        func apps() async throws -> [String] {
            try await bench.database.writer.read { try String.fetchAll($0, sql: "SELECT app FROM ai_read ORDER BY id") }
        }
        let bench = try BackupBench()
        try await bench.seed()
        try await add("Before the backup")
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        bench.setToday("2026-12-16")
        try await bench.database.writer.write { try $0.execute(sql: "DELETE FROM ai_read") }
        try await add("After the backup")
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        #expect(try await bench.restorer.preview(opened, database: bench.database).newerCount == 0)
        let result = try await bench.restorer.restore(opened, from: origin, options: RestoreOptions(keepsNewerEntries: keepsNewerEntries), database: bench.database)
        #expect(result.keptEntries == 0)
        #expect(try await apps() == ["After the backup"])
        try await add("After the restore")
        _ = try await bench.restorer.undo(database: bench.database)
        #expect(try await apps() == ["After the backup", "After the restore"])
    }

    @Test("A new Mac gets the list of what AI apps read from the backup")
    func readHistoryOnNewMac() async throws {
        let old = try BackupBench()
        try await old.seed()
        try await old.database.writer.write {
            try $0.execute(sql: "INSERT INTO ai_read (read_at, client, app, data, allowed) VALUES ('2026-12-14T08:00:00Z', 'a', 'Claude', '[]', 'clicked')")
        }
        try old.addRemote(encrypted: false)
        _ = try await old.runner.run(["nas"])
        let new = try BackupBench(mac: "New Mac", remote: old.remote, history: false)
        let place = try #require(try old.vault.loadSettings().backupPlace("nas"))
        let origin = RestoreOrigin.place(place, try #require(try await new.places.backups(in: place).first))
        let opened = try await new.restorer.open(origin)
        defer { opened.discard() }
        _ = try await new.restorer.restore(opened, from: origin, database: new.database)
        #expect(try await new.count("ai_read") == 1)
    }

    @Test("Newer entries can be left out, and undo is offered for a week")
    func withoutNewer() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        bench.setToday("2026-12-16")
        try await logMeal(bench, "Soup", at: "2026-12-15T12:00:00Z")
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        let result = try await bench.restorer.restore(opened, from: origin, options: RestoreOptions(keepsNewerEntries: false), database: bench.database)
        #expect(result.keptEntries == 0)
        #expect(try await meals(bench.database) == ["Rice"])
        #expect(bench.restorer.undoInfo()?.backupDate == TestVault.noon("2026-12-14"))
        bench.setToday("2026-12-24")
        #expect(bench.restorer.undoInfo() == nil)
    }

    @Test("Entries logged in the same second as the backup are neither lost nor doubled")
    func sameSecond() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try await logMeal(bench, "In the backup", at: "2026-12-14T12:00:00Z")
        try await logMeal(bench, "Twice", at: "2026-12-14T12:00:00Z")
        try await logMeal(bench, "Twice", at: "2026-12-14T12:00:00Z")
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        try await logMeal(bench, "Twice", at: "2026-12-14T12:00:00Z")
        try await logMeal(bench, "Just after", at: "2026-12-14T12:00:00Z")
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        #expect(try await bench.restorer.preview(opened, database: bench.database).newerCount == 2)
        #expect(try await bench.restorer.restore(opened, from: origin, database: bench.database).keptEntries == 2)
        #expect(try await meals(bench.database) == ["Rice", "In the backup", "Twice", "Twice", "Twice", "Just after"])
    }

    @Test("An encrypted backup restores on a new Mac with the passphrase or the words", arguments: [true, false])
    func newMac(_ usesWords: Bool) async throws {
        let old = try BackupBench()
        try await old.seed()
        try old.addRemote(encrypted: true)
        let key = BackupKey.random()
        try old.encryption.turnOn(key, password: .password("correct horse battery"))
        try old.vault.updateSettings { $0.syncIntervalHours = 7 }
        _ = try await old.runner.run(["nas"])

        let new = try BackupBench(mac: "New Mac", remote: old.remote, history: false)
        let place = try #require(try old.vault.loadSettings().backupPlace("nas"))
        let backup = try #require(try await new.places.backups(in: place).first)
        let origin = RestoreOrigin.place(place, backup)
        do {
            _ = try await new.restorer.open(origin)
            Issue.record("opened without a key")
        } catch BackupError.locked(let header) {
            #expect(header.keyID == key.id)
        }
        let opened = try await new.restorer.open(origin, unlock: usesWords ? .words(key.words) : .passphrase("correct horse battery"))
        defer { opened.discard() }
        let result = try await new.restorer.restore(opened, from: origin, database: new.database)
        #expect(result.restoredFiles == 2)
        #expect(result.missingFiles == 0)
        #expect(!result.canUndo)
        #expect(try await new.count("daily_summary") == 20)
        let settings = try new.vault.loadSettings()
        #expect(settings.syncIntervalHours == 7)
        #expect(settings.historyStart == CalendarDate("2026-01-01"))
        #expect(settings.backupPlaces == [.thisMac])
        #expect(settings.vaultID != (try old.vault.loadSettings().vaultID) || settings.vaultID == nil)
        #expect(settings.backupEncryption?.keyID == key.id)
        #expect(try new.encryption.currentKey() == key)
    }

    @Test("Settings come back only when asked, and never touch places or encryption")
    func settings() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        try bench.vault.updateSettings { $0.syncIntervalHours = 4 }
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        try bench.vault.updateSettings {
            $0.syncIntervalHours = 9
            $0.watchStaysConnected = true
            $0.watchPauseMinutes = 15
        }
        try bench.addRemote()
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        _ = try await bench.restorer.restore(opened, from: origin, database: bench.database)
        #expect(try bench.vault.loadSettings().syncIntervalHours == 9)
        bench.advance(60)
        _ = try await bench.restorer.restore(opened, from: origin, options: RestoreOptions(restoresSettings: true), database: bench.database)
        let settings = try bench.vault.loadSettings()
        #expect(settings.syncIntervalHours == 4)
        #expect(settings.watchStaysConnected)
        #expect(settings.watchPauseMinutes == 15)
        #expect(settings.backupPlaces.map(\.id) == ["this-mac", "nas"])
        _ = try await bench.restorer.undo(database: bench.database)
        #expect(try bench.vault.loadSettings().syncIntervalHours == 9)
    }

    @Test("Backups from older FitVault versions open as files")
    func oldFormat() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        let file = try await bench.oldBackup(in: bench.remote.appendingPathComponent("Old"), day: "2026-12-14")
        try await bench.database.writer.write { try $0.execute(sql: "DELETE FROM daily_summary") }
        for id in [7, 8] {
            try FileManager.default.removeItem(at: bench.paths.activityFile(id: id))
        }
        let origin = RestoreOrigin.file(file)
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        #expect(opened.isOldFormat)
        let result = try await bench.restorer.restore(opened, from: origin, database: bench.database)
        #expect(result.restoredFiles == 2)
        #expect(try await bench.count("daily_summary") == 20)
    }

    @Test("Activity files that no backup holds are downloaded again later")
    func missingFiles() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        for name in bench.files(bench.paths.backups.appendingPathComponent("files")) {
            let file = bench.paths.backups.appendingPathComponent("files/\(name)")
            if name.hasPrefix("7-") {
                try Data("changed".utf8).write(to: file)
            }
        }
        for id in [7, 8] {
            try FileManager.default.removeItem(at: bench.paths.activityFile(id: id))
        }
        let result = try await bench.restorer.restore(opened, from: origin, database: bench.database)
        #expect(result.restoredFiles == 1)
        #expect(result.missingFiles == 1)
        #expect(try await bench.database.writer.read { try Int.fetchAll($0, sql: "SELECT activity_id FROM activity_file") } == [8])
    }

    @Test("A saved copy holds everything in one file", arguments: [false, true])
    func savedCopy(_ encrypted: Bool) async throws {
        let bench = try BackupBench()
        try await bench.seed()
        if encrypted {
            try bench.encryption.turnOn(.random(), password: .password("correct horse battery"))
        }
        let file = bench.remote.appendingPathComponent("My copy.fitvault")
        try await bench.runner.saveCopy(to: file, encrypted: encrypted)
        #expect(try BackupCrypto.isEncrypted(file) == encrypted)
        let new = try BackupBench(history: false)
        let origin = RestoreOrigin.file(file)
        let opened = try await new.restorer.open(origin, unlock: encrypted ? .passphrase("correct horse battery") : .keychain)
        defer { opened.discard() }
        let result = try await new.restorer.restore(opened, from: origin, database: new.database)
        #expect(result.restoredFiles == 2)
        #expect(try await new.count("activity") == 2)
    }

    @Test("A damaged vault is moved aside, not deleted")
    func damagedVault() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        try bench.database.writer.close()
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: bench.paths.database.path + suffix)
        }
        try Data("not a database, but long enough to look at".utf8).write(to: bench.paths.database)
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        let result = try await bench.restorer.restore(opened, from: origin, database: nil)
        let kept = try #require(result.damagedVault)
        #expect(bench.files(kept).contains("fitvault.sqlite"))
        #expect(!result.canUndo)
        let database = try bench.vault.openDatabase()
        #expect(try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 20)
    }

    @Test("Files that aren't usable backups are refused with a reason")
    func refused() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        let folder = try WorkFolder()
        defer { folder.remove() }

        func attempt(_ file: URL) async -> BackupError? {
            do {
                try await bench.restorer.open(.file(file)).discard()
                return nil
            } catch {
                return error as? BackupError
            }
        }

        let text = folder.file("text.fitvault")
        try Data("hello, this is no backup".utf8).write(to: text)
        #expect(await attempt(text) == .notABackup)
        try Data().write(to: text)
        #expect(await attempt(text) == .notABackup)

        let other = folder.file("other.sqlite")
        let queue = try DatabaseQueue(path: other.path)
        try await queue.write { try $0.execute(sql: "CREATE TABLE a (b)") }
        try queue.close()
        #expect(await attempt(other) == .notABackup)

        let trigger = try await bench.oldBackup(in: folder.url, day: "2026-12-01")
        let edited = try DatabaseQueue(path: trigger.path)
        try await edited.write { try $0.execute(sql: "CREATE TRIGGER t AFTER INSERT ON activity BEGIN DELETE FROM activity; END") }
        try edited.close()
        #expect(await attempt(trigger) == .notABackup)

        let newer = try await bench.oldBackup(in: folder.url, day: "2026-12-02")
        let future = try DatabaseQueue(path: newer.path)
        try await future.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-future')") }
        try future.close()
        #expect(await attempt(newer) == .newerVersion(nil))

        let contents = folder.file("contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data(#"{"format":2,"appVersion":"9.0"}"#.utf8).write(to: contents.appendingPathComponent("manifest.json"))
        let archive = folder.file("newer.fitvault")
        try Archive.zip(directory: contents, to: archive, keepParent: false)
        #expect(await attempt(archive) == .newerVersion("9.0"))

        _ = try await bench.runner.run()
        let good = bench.paths.backups.appendingPathComponent("2026-12-14T120000Z.fitvault")
        let unpacked = folder.file("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        for name in try Archive.entries(good) {
            try Archive.extract(name, from: good, to: unpacked.appendingPathComponent(name))
        }
        try Data("{}".utf8).write(to: unpacked.appendingPathComponent("settings.json"))
        let tampered = folder.file("tampered.fitvault")
        try Archive.zip(directory: unpacked, to: tampered, keepParent: false)
        if case .damaged = await attempt(tampered) {} else {
            Issue.record("a changed part was accepted")
        }
    }

    @Test("A restore waits for a running sync and refuses to run beside a backup")
    func locks() async throws {
        let bench = try BackupBench()
        try await bench.seed()
        _ = try await bench.runner.run()
        let origin = try await bench.newest()
        let opened = try await bench.restorer.open(origin)
        defer { opened.discard() }
        let busy = try BackupLock.take(bench.paths)
        await #expect(throws: BackupError.busy) {
            _ = try await bench.restorer.restore(opened, from: origin, database: bench.database)
        }
        withExtendedLifetime(busy) {}

        let events = Locked<[RestoreEvent]>([])
        let holder = Locked<SyncLock?>(try SyncLock(url: bench.paths.syncLock))
        let restoring = Task {
            try await bench.restorer.restore(opened, from: origin, database: bench.database) { event in
                events.withValue { $0.append(event) }
                if event == .waitingForSync {
                    holder.withValue { $0 = nil }
                }
            }
        }
        _ = try? await restoring.value
        #expect(events.current.first == .waitingForSync)
    }
}
