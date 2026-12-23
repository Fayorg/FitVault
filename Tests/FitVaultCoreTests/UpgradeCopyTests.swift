import Foundation
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Copy before upgrading")
struct UpgradeCopyTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-upgrade-\(UUID().uuidString)", isDirectory: true)

    var url: URL {
        root.appendingPathComponent("fitvault.sqlite")
    }

    var copies: [URL] {
        UpgradeCopy.copies(in: UpgradeCopy.folder(for: url))
    }

    func makeOldVault() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try Migrations.migrator.migrate(pool, upTo: "v1-schema")
        try pool.write { db in
            try db.execute(sql: "INSERT INTO daily_summary (date, steps) VALUES ('2026-12-13', 12345)")
        }
        try pool.close()
    }

    @Test("A new vault and an up-to-date vault are not copied")
    func noCopy() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try AppDatabase.open(at: url)
        _ = try AppDatabase.open(at: url)
        #expect(copies.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: UpgradeCopy.folder(for: url).path))
    }

    @Test("An older vault is copied with its old schema before it is upgraded")
    func copiesBeforeUpgrading() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try makeOldVault()
        let database = try AppDatabase.open(at: url)
        #expect(try database.reader.read { try $0.tableExists("sleep_stage") })

        let copy = try #require(copies.first)
        #expect(copies.count == 1)
        let queue = try DatabaseQueue(path: copy.path)
        let (steps, applied) = try queue.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT steps FROM daily_summary WHERE date = '2026-12-13'"),
                try Migrations.migrator.appliedIdentifiers(db)
            )
        }
        #expect(steps == 12345)
        #expect(applied == ["v1-schema"])
        let permissions = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        _ = try AppDatabase.open(at: url)
        #expect(copies.count == 1)
    }

    @Test("A vault from a newer FitVault opens without a copy")
    func newerVault() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try AppDatabase.open(at: url)
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999-future')")
        }
        _ = try AppDatabase.open(at: url)
        #expect(copies.isEmpty)
    }

    @Test("Only the newest copies are kept")
    func keepsNewest() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try makeOldVault()
        let pool = try DatabasePool(path: url.path)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let saved = try (0..<5).map { index in
            try #require(try UpgradeCopy.saveIfNeeded(pool, at: url, now: start.addingTimeInterval(Double(index) * 60))).lastPathComponent
        }
        #expect(copies.map(\.lastPathComponent) == Array(saved.suffix(3).reversed()))
    }

    @Test("The vault is not upgraded when the copy can't be saved")
    func failedCopy() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try makeOldVault()
        try Data().write(to: UpgradeCopy.folder(for: url))
        #expect(throws: UpgradeError.self) {
            try AppDatabase.open(at: url)
        }
        let pool = try DatabasePool(path: url.path)
        #expect(try pool.read { try !$0.tableExists("sleep_stage") })
        #expect(try pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") } == 1)
    }
}
