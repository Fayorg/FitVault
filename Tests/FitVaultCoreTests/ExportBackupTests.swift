import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

func seedVault(_ vault: TestVault) async throws {
    try await vault.database.writer.write { db in
        for offset in 0..<20 {
            let day = CalendarDate("2026-11-25")!.adding(days: offset).description
            try db.execute(sql: "INSERT INTO daily_summary (date, steps, total_kcal, resting_hr) VALUES (?, ?, 2500, 52)", arguments: [day, 9000 + offset])
            try db.execute(sql: "INSERT INTO weight (ts_gmt, date, weight_kg, source) VALUES (?, ?, ?, 'MANUAL')", arguments: [offset, day, 72 + Double(offset) * 0.05])
        }
        try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name, duration_s) VALUES (7, '2026-12-10', '2026-12-10T18:00:00', 'strength_training', 'Push, \"heavy\"', 3600)")
        try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name, duration_s) VALUES (8, '2026-11-26', '2026-11-26T07:00:00', 'running', 'Run', 1800)")
        try db.execute(sql: "INSERT INTO exercise_set (activity_id, idx, category, reps, sets) VALUES (7, 0, 'BENCH_PRESS', 24, 3)")
        try db.execute(sql: "INSERT INTO activity_file (activity_id, path, bytes, sha256, downloaded_at) VALUES (7, '7.zip', 3, 'x', 'now')")
        try db.execute(sql: "INSERT INTO meal_log (date, description, kcal, protein_g, created_at) VALUES ('2026-12-10', 'Rice\nand beans', 700, 30, 'now')")
        try db.storeRaw(dataset: "sleep", key: "2026-12-10", date: "2026-12-10", status: 200, body: Data(#"{"sleepTimeSeconds":27000}"#.utf8), fetchedAt: Date())
        try db.storeRaw(dataset: "sleep", key: "2025-01-01", date: "2025-01-01", status: 200, body: Data(#"{"sleepTimeSeconds":1}"#.utf8), fetchedAt: Date())
        try db.storeRaw(dataset: "activity_details", key: "7", date: nil, status: 200, body: Data(#"{"activityId":7}"#.utf8), fetchedAt: Date())
        try db.storeRaw(dataset: "activity_details", key: "8", date: nil, status: 200, body: Data(#"{"activityId":8}"#.utf8), fetchedAt: Date())
        try db.storeRaw(dataset: "profile", key: "current", date: nil, status: 200, body: Data(#"{"measurementSystem":"metric"}"#.utf8), fetchedAt: Date())
    }
    try Data("PK!".utf8).write(to: vault.paths.activityFile(id: 7))
}

func unzip(_ url: URL) throws -> URL {
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("unzip-\(UUID().uuidString)")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", url.path, target.path]
    try process.run()
    process.waitUntilExit()
    let folder = try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).first!
    return folder
}

@Suite("Export and backup")
struct ExportBackupTests {
    func exporter(_ vault: TestVault) -> Exporter {
        let clock = vault.clock
        return Exporter(database: vault.database, paths: vault.paths, timeZone: TimeZone(identifier: "UTC")!, clock: { clock.current })
    }

    @Test("Zips leave out macOS metadata")
    func zipWithoutMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.csv")
        try Data("x\r\n".utf8).write(to: file)
        let value = Data("1".utf8)
        let status = value.withUnsafeBytes { setxattr(file.path, "ch.eliebaier.fitvault.test", $0.baseAddress, value.count, 0, 0) }
        #expect(status == 0)
        let zip = root.appendingPathComponent("export.zip")
        try Archive.zip(directory: folder, to: zip)
        let listing = Process()
        let pipe = Pipe()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        listing.arguments = ["-1", zip.path]
        listing.standardOutput = pipe
        try listing.run()
        listing.waitUntilExit()
        let entries = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(entries.sorted() == ["export/", "export/a.csv"])
        try? FileManager.default.removeItem(at: root)
    }

    @Test("CSV fields are quoted only when needed")
    func csvEscaping() {
        #expect(CSV.line(["a", "b,c", "say \"hi\"", "x\ny", ""]) == "a,\"b,c\",\"say \"\"hi\"\"\",\"x\ny\",\r\n")
    }

    @Test("CSV export writes one file per table, filtered by date")
    func csvExport() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        let result = try await exporter(vault).export(.csv, from: CalendarDate("2026-12-01"), to: CalendarDate("2026-12-14"))
        #expect(result.url.lastPathComponent == "fitvault-csv-2026-12-01_2026-12-14.zip")
        let folder = try unzip(result.url)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files.contains("daily_summary.csv"))
        #expect(files.contains("weekly.csv"))
        #expect(files.contains("README.txt"))
        let daily = try String(contentsOf: folder.appendingPathComponent("daily_summary.csv"), encoding: .utf8)
        let lines = daily.split(separator: "\r\n")
        #expect(lines.count == 15)
        #expect(lines.first?.hasPrefix("date,") == true)
        let activity = try String(contentsOf: folder.appendingPathComponent("activity.csv"), encoding: .utf8)
        #expect(activity.contains("\"Push, \"\"heavy\"\"\""))
        #expect(!activity.contains("Run"))
        let sets = try String(contentsOf: folder.appendingPathComponent("exercise_set.csv"), encoding: .utf8)
        #expect(sets.contains("BENCH_PRESS"))
        let weights = try String(contentsOf: folder.appendingPathComponent("weight.csv"), encoding: .utf8)
        #expect(weights.contains(",72.3,"))
    }

    @Test("JSON export holds every table")
    func jsonExport() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        let result = try await exporter(vault).export(.json)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: result.url)) as? [String: Any]
        #expect(object?["format"] as? String == "fitvault-export")
        let tables = object?["tables"] as? [String: Any]
        #expect((tables?["daily_summary"] as? [Any])?.count == 20)
        #expect((tables?["meal_log"] as? [[String: Any]])?.first?["description"] as? String == "Rice\nand beans")
    }

    @Test("Raw export keeps exact payloads in range and the matching activity details")
    func rawExport() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        let result = try await exporter(vault).export(.raw, from: CalendarDate("2026-12-01"), to: CalendarDate("2026-12-14"))
        #expect(result.items == 3)
        let folder = try unzip(result.url)
        let body = try Data(contentsOf: folder.appendingPathComponent("sleep/2026-12-10.json"))
        #expect(body == Data(#"{"sleepTimeSeconds":27000}"#.utf8))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("activity_details/7.json").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("activity_details/8.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.csv").path))
    }

    @Test("SQLite and FIT exports")
    func sqliteAndFit() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        let snapshot = try await exporter(vault).export(.sqlite)
        let queue = try DatabaseQueue(path: snapshot.url.path)
        let rows = try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM daily_summary") }
        #expect(rows == 20)
        let fit = try await exporter(vault).export(.fit)
        #expect(fit.items == 1)
        let folder = try unzip(fit.url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["2026-12-10_strength_training_7.zip"])
    }

    @Test("The AI summary has weekly and daily tables")
    func summary() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        let result = try await exporter(vault).export(.summary)
        let text = try String(contentsOf: result.url, encoding: .utf8)
        #expect(text.contains("## Weekly"))
        #expect(text.contains("## Last 14 days"))
        #expect(text.contains("| 2026-12-14 |"))
        #expect(text.count < 20_000)
    }

    @Test("Retention keeps 14 daily and 8 weekly snapshots")
    func retention() {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = TestVault.noon("2026-12-14")
        var dates: [Date] = []
        for day in 0..<120 {
            dates.append(start.addingTimeInterval(Double(-day) * 86400))
            dates.append(start.addingTimeInterval(Double(-day) * 86400 - 3600))
        }
        let keep = BackupManager.retained(dates, daily: 14, weekly: 8, calendar: calendar)
        let kept = keep.map { dates[$0] }.sorted(by: >)
        #expect(kept.first == start)
        #expect(kept.count == 14 + 5)
        #expect(kept.last! > start.addingTimeInterval(-8 * 7 * 86400))
        #expect(BackupManager.retained([], daily: 14, weekly: 8, calendar: calendar).isEmpty)
    }

    @Test("Backups are verified snapshots, copy FIT files incrementally and prune old ones")
    func backup() async throws {
        let vault = try TestVault()
        try await seedVault(vault)
        var settings = Settings()
        settings.backupDailyRetention = 2
        settings.backupWeeklyRetention = 0
        let clock = vault.clock
        let manager = BackupManager(database: vault.database, paths: vault.paths, settings: settings, timeZone: TimeZone(identifier: "UTC")!, clock: { clock.current })

        let first = try await manager.backup()
        #expect(first.copiedActivityFiles == 1)
        #expect(first.snapshot.url.lastPathComponent == "fitvault-20261214-120000.sqlite")
        let queue = try DatabaseQueue(path: first.snapshot.url.path)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM weight") } == 20)
        try queue.close()

        vault.setToday("2026-12-15")
        let second = try await manager.backup()
        #expect(second.copiedActivityFiles == 0)
        vault.setToday("2026-12-16")
        let third = try await manager.backup()
        #expect(third.removed.map(\.lastPathComponent) == ["fitvault-20261214-120000.sqlite"])
        #expect(manager.snapshots().count == 2)
        #expect(manager.latest?.createdAt == TestVault.noon("2026-12-16"))
    }

    @Test("A missing external backup folder is reported")
    func missingFolder() async throws {
        let vault = try TestVault()
        var settings = Settings()
        settings.backupFolder = "/Volumes/fitvault-test-missing-disk/Backups"
        let manager = BackupManager(database: vault.database, paths: vault.paths, settings: settings)
        await #expect(throws: BackupError.self) {
            _ = try await manager.backup()
        }
    }
}
