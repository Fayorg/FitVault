import BackupStores
import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Backups of a locked vault")
struct LockedBackupTests {
    static func restorer(_ bench: LockBench) -> RestoreManager {
        let clock = bench.bench.clock
        return RestoreManager(vault: bench.vault, secrets: bench.vault.secrets, connector: bench.bench.connector, mac: bench.bench.mac, timeZone: BackupBench.utc, clock: { clock.current })
    }

    @Test("Preparing a backup never writes readable data, and any FitVault can open the result")
    func package() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        let settings = try bench.vault.loadSettings()
        let package = try await BackupArchive.make(database: database, files: bench.vault.activityFiles, settings: settings, date: TestVault.noon("2026-12-14"), mac: "Test Mac", embedsActivityFiles: true)
        defer { package.folder.remove() }
        #expect(bench.bench.files(package.folder.url).isEmpty)
        #expect(throws: BackupError.encryptionNotSetUp) { try package.readable() }

        let file = try package.encrypted(key: bench.backupKey, header: #require(settings.backupEncryption))
        #expect(try LockBench.readable(in: package.folder.url).isEmpty)
        for inMemory in [false, true] {
            let opened = try BackupReader.open(file, inMemory: inMemory) { _ in bench.backupKey }
            defer { opened.discard() }
            #expect(opened.manifest == package.manifest)
            #expect(opened.settings?.askBeforeAI == true)
            #expect(opened.manifest.rows["meal_log"] == 1)
            #expect(try opened.embeddedFiles?.read(opened.manifest.activityFiles[0].storedName(key: nil)) == Data("activity file 7".utf8))
            let queue = try opened.openDatabase()
            #expect(try await queue.read { try String.fetchOne($0, sql: "SELECT description FROM meal_log") } == "Rice")
            #expect(try LockBench.readable(in: opened.folder.url).isEmpty == inMemory)
        }
    }

    @Test("Every backup is encrypted, even in a place that used to be readable")
    func run() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        try bench.vault.updateSettings {
            for var place in $0.backupPlaces {
                place.encrypted = false
                $0.setBackupPlace(place)
            }
        }
        let report = try await bench.runner(database).run()
        #expect(report.problems.isEmpty)
        #expect(report.outcomes.count == 2)
        #expect(report.outcomes.allSatisfy { $0.checked && $0.uploadedFiles == 2 && $0.name.hasSuffix(BackupName.encryptedSuffix) })
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)

        let file = bench.paths.root.appendingPathComponent("copy.fitvault")
        try await bench.runner(database).saveCopy(to: file, encrypted: false)
        #expect(try BackupCrypto.isEncrypted(file))
    }

    @Test("Restoring into a locked vault keeps it locked, and can be undone")
    func restore() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        _ = try await bench.runner(database).run()
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM daily_summary")
            try db.execute(sql: "INSERT INTO meal_log (date, description, kcal, created_at) VALUES ('2026-12-14', 'Rice', 300, '2026-12-14T20:00:00Z')")
        }
        try FileManager.default.removeItem(at: bench.paths.activityFile(id: 7))
        bench.bench.advance(86400)

        let restorer = Self.restorer(bench)
        let origin = try await bench.bench.newest()
        let backup = try await restorer.open(origin)
        #expect(try LockBench.readable(in: backup.folder.url).isEmpty)
        let preview = try await restorer.preview(backup, database: database)
        #expect(preview.newerCount == 1)
        let result = try await restorer.restore(backup, from: origin, database: database)
        backup.discard()
        #expect(result.keptEntries == 1)
        #expect(result.restoredFiles == 1)
        #expect(result.canUndo)
        #expect(try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 20)
        #expect(try bench.vault.activityFiles.read(7) == Data("activity file 7".utf8))
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        #expect(bench.vault.lock.isOn)

        _ = try await restorer.undo(database: database)
        #expect(try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 0)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        let reopened = try bench.vault.openDatabase()
        #expect(try await reopened.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 2)
    }

    @Test("Backups from before the lock can be restored and then encrypted")
    func older() async throws {
        let bench = try await LockBench()
        _ = try await bench.bench.runner.run([BackupPlace.thisMacID])
        _ = try await bench.bench.oldBackup(in: bench.paths.backups, day: "2026-12-01")
        let database = try await bench.turnOn()
        #expect(await ReadableCopies.find(bench.vault, keyFile: bench.keyFile).backups == 2)
        try await database.writer.write { try $0.execute(sql: "DELETE FROM meal_log") }
        let restorer = Self.restorer(bench)
        let place = try #require(try bench.vault.loadSettings().backupPlace(BackupPlace.thisMacID))
        for stored in try await bench.bench.places.backups(in: place) {
            let origin = RestoreOrigin.place(place, stored)
            let backup = try await restorer.open(origin)
            #expect(backup.isOldFormat == stored.isOldFormat)
            #expect(try LockBench.readable(in: backup.folder.url).isEmpty)
            let result = try await restorer.restore(backup, from: origin, database: database)
            backup.discard()
            #expect(result.missingFiles == 0)
            #expect(try await database.writer.read { try String.fetchOne($0, sql: "SELECT description FROM meal_log") } == "Rice")
            bench.bench.advance(60)
        }
        #expect(try await bench.runner(database).encryptReadableBackups(in: BackupPlace.thisMacID) == 2)
        #expect(await ReadableCopies.find(bench.vault, keyFile: bench.keyFile).isEmpty)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
    }

    @Test("A damaged locked vault is replaced by a locked one")
    func damaged() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        _ = try await bench.runner(database).run()
        try database.writer.close()
        try Data(repeating: 7, count: 9000).write(to: bench.paths.database)
        #expect(throws: (any Error).self) { try bench.vault.openDatabase() }
        let origin = try await bench.bench.newest()
        let restorer = Self.restorer(bench)
        let backup = try await restorer.open(origin)
        defer { backup.discard() }
        let result = try await restorer.restore(backup, from: origin, database: nil)
        #expect(result.damagedVault != nil)
        #expect(try LockBench.readable(in: bench.paths.root).isEmpty)
        #expect(try await bench.vault.openDatabase().writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 1)
    }

    @Test("A backup of a locked vault opens on a Mac without the lock")
    func otherMac() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        _ = try await bench.runner(database).run()
        let mac = try BackupBench(mac: "New Mac", remote: bench.bench.remote, history: false)
        try mac.addRemote(encrypted: true)
        let place = try #require(try mac.vault.loadSettings().backupPlace("nas"))
        let stored = try #require(try await mac.places.backups(in: place).first)
        let backup = try await mac.restorer.open(.place(place, stored), unlock: .words(bench.backupKey.words))
        defer { backup.discard() }
        let result = try await mac.restorer.restore(backup, from: .place(place, stored), database: mac.database)
        #expect(result.restoredFiles == 2)
        #expect(!mac.vault.lock.isOn)
        #expect(try await mac.count("meal_log") == 1)
        #expect(try Data(contentsOf: mac.paths.activityFile(id: 8)) == Data("activity file 8".utf8))
    }

    @Test("Exports of a locked vault are readable, syncing into it isn't")
    func exportAndSync() async throws {
        let bench = try await LockBench()
        let database = try await bench.turnOn()
        let exporter = bench.vault.exporter(database)
        let copy = try await exporter.export(.sqlite).url
        #expect(try await DatabaseQueue(path: copy.path).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM meal_log") } == 1)
        let fit = try await exporter.export(.fit)
        #expect(fit.items == 2)
        let listing = try Archive.entries(fit.url)
        let entry = try #require(listing.first { $0.hasSuffix("running_7.zip") })
        let target = bench.paths.exports.appendingPathComponent("seven")
        try Archive.extract(entry, from: fit.url, to: target)
        #expect(try Data(contentsOf: target) == Data("activity file 7".utf8))
        #expect(await ReadableCopies.find(bench.vault, keyFile: bench.keyFile).exports == 3)

        let source = MockSource { _ in MockReply(status: 200, data: Data("new activity file".utf8)) }
        let engine = bench.vault.makeEngine(database: database, source: source, settings: try bench.vault.loadSettings())
        try await engine.downloadActivityFile(id: 8, source: source) { _ in }
        #expect(try bench.vault.activityFiles.read(8) == Data("new activity file".utf8))
        #expect(try LockBench.readable(in: bench.paths.activities, texts: ["new activity file"]).isEmpty)
    }
}

@Suite("Zip in memory")
struct ZipDataTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-zip-\(UUID().uuidString)", isDirectory: true)

    static let samples: [(String, Data)] = [
        ("empty", Data()),
        ("short.txt", Data("made up".utf8)),
        ("long.txt", Data(String(repeating: "made up text ", count: 50_000).utf8)),
        ("files/7-abc.zip", Data((0..<70_000).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })),
    ]

    @Test("What it writes opens with unzip, and it reads what ditto writes")
    func roundTrip() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var written = Data()
        var writer = ZipWriter { written.append($0) }
        for (name, data) in Self.samples {
            try writer.add(name, data)
        }
        try writer.finish()
        let file = folder.appendingPathComponent("written.zip")
        try written.write(to: file)
        #expect(try Archive.entries(file) == Self.samples.map(\.0))
        let own = try ZipReader(written)
        let contents = folder.appendingPathComponent("contents")
        for (name, data) in Self.samples {
            let target = folder.appendingPathComponent("out")
            try Archive.extract(name, from: file, to: target)
            #expect(try Data(contentsOf: target) == data)
            #expect(try own.contents(name) == data)
            let source = contents.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: source)
        }
        let ditto = folder.appendingPathComponent("ditto.zip")
        try Archive.zip(directory: contents, to: ditto, keepParent: false)
        let reader = try ZipReader(Data(contentsOf: ditto))
        for (name, data) in Self.samples {
            #expect(try reader.contents(name) == data)
        }
        #expect(try reader.contents("missing") == nil)
    }

    @Test("Damaged archives are refused")
    func damaged() throws {
        var written = Data()
        var writer = ZipWriter { written.append($0) }
        for (name, data) in Self.samples {
            try writer.add(name, data)
        }
        try writer.finish()
        #expect(throws: BackupError.self) { try ZipReader(Data()) }
        #expect(throws: BackupError.self) { try ZipReader(written.dropLast(30)) }
        for offset in stride(from: 0, to: written.count, by: 997) {
            var changed = written
            changed[offset] ^= 0xFF
            for (name, data) in Self.samples {
                if let read = try? ZipReader(changed).contents(name) {
                    #expect(read == data)
                }
            }
        }
    }
}
