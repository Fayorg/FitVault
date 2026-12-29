import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Database")
struct DatabaseTests {
    @Test("Migrations create every table and view")
    func schema() async throws {
        let database = try AppDatabase.inMemory()
        let names = try await database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")
        }
        for name in [
            "raw_payload", "activity_file", "sync_state", "sync_run", "daily_summary", "sleep", "hrv", "weight",
            "vo2max", "heart_rate_daily", "activity", "exercise_set", "workout_step", "nutrition_daily", "food_log",
            "weight_goal", "profile", "goal", "training_plan", "meal_plan", "grocery_list", "note", "meal_log",
            "strength_log", "steps_interval", "connect_web_restore", "sleep_stage", "ai_read", "v_weight_daily", "v_nutrition_daily", "v_week",
        ] {
            #expect(names.contains(name), "missing \(name)")
        }
    }

    @Test("The 15-minute steps migration upgrades an existing vault")
    func stepsIntervalMigration() throws {
        let queue = try DatabaseQueue()
        try Migrations.migrator.migrate(queue, upTo: "v1-schema")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO daily_summary (date, steps) VALUES ('2026-12-13', 12345)")
        }
        #expect(try queue.read { try !$0.tableExists("steps_interval") })
        try Migrations.migrator.migrate(queue)
        let (exists, key, indexes, steps) = try queue.read { db in
            (
                try db.tableExists("steps_interval"),
                try db.primaryKey("steps_interval").columns,
                try db.indexes(on: "steps_interval").map(\.name),
                try Int.fetchOne(db, sql: "SELECT steps FROM daily_summary WHERE date = '2026-12-13'")
            )
        }
        #expect(exists)
        #expect(key == ["date", "start_gmt"])
        #expect(indexes.contains("steps_interval_start_gmt"))
        #expect(steps == 12345)
    }

    @Test("The sleep stage migration upgrades an existing vault")
    func sleepStageMigration() throws {
        let queue = try DatabaseQueue()
        try Migrations.migrator.migrate(queue, upTo: "v3-connect-web-restore")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO sleep (date, duration_s, deep_s) VALUES ('2026-12-13', 27000, 5400)")
        }
        #expect(try queue.read { try !$0.tableExists("sleep_stage") })
        try Migrations.migrator.migrate(queue)
        let (exists, key, deep) = try queue.read { db in
            (
                try db.tableExists("sleep_stage"),
                try db.primaryKey("sleep_stage").columns,
                try Int.fetchOne(db, sql: "SELECT deep_s FROM sleep WHERE date = '2026-12-13'")
            )
        }
        #expect(exists)
        #expect(key == ["date", "start_gmt"])
        #expect(deep == 5400)
    }

    @Test("Raw payloads are deduplicated by content hash")
    func rawDedupe() async throws {
        let database = try AppDatabase.inMemory()
        let body = Data(#"{"a":1}"#.utf8)
        let results = try await database.writer.write { db -> [Bool] in
            [
                try db.storeRaw(dataset: "x", key: "k", date: "2026-01-01", status: 200, body: body, fetchedAt: Date()),
                try db.storeRaw(dataset: "x", key: "k", date: "2026-01-01", status: 200, body: body, fetchedAt: Date()),
                try db.storeRaw(dataset: "x", key: "k", date: "2026-01-01", status: 200, body: Data(#"{"a":2}"#.utf8), fetchedAt: Date()),
            ]
        }
        #expect(results == [true, false, true])
        let rows = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM raw_payload") }
        #expect(rows == 1)
    }

    @Test("Weekly view groups by Monday weeks")
    func weekView() async throws {
        let database = try AppDatabase.inMemory()
        try await database.writer.write { db in
            for (date, steps) in [("2026-12-07", 1000), ("2026-12-13", 2000), ("2026-12-14", 4000)] {
                try db.upsert("daily_summary", [("date", date), ("steps", steps)], conflict: ["date"])
            }
        }
        let weeks = try await database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT week_start FROM v_week ORDER BY week_start")
        }
        #expect(weeks == ["2026-12-07", "2026-12-14"])
        let steps = try await database.writer.read { db in
            try Double.fetchAll(db, sql: "SELECT avg_steps FROM v_week ORDER BY week_start")
        }
        #expect(steps == [1500, 4000])
    }

    @Test("Read-only connections reject writes")
    func readOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-ro-\(UUID().uuidString)")
        let url = root.appendingPathComponent("test.sqlite")
        _ = try AppDatabase.open(at: url)
        let reader = try AppDatabase.openReadOnly(at: url)
        await #expect(throws: (any Error).self) {
            try await reader.read { db in
                try db.execute(sql: "INSERT INTO note (date, text, created_at) VALUES ('2026-01-01', 'x', 'x')")
            }
        }
    }

    @Test("Status reports where the data starts and whether the history is complete")
    func historyStatus() async throws {
        let database = try AppDatabase.inMemory()
        var settings = Settings()
        let enabled: Set<Dataset> = [.sleep, .weight, .profile]
        settings.datasetOverrides = Dictionary(uniqueKeysWithValues: Dataset.allCases.map { ($0.rawValue, enabled.contains($0)) })
        let pending = try await database.writer.write { db -> VaultStatus in
            var sleep = SyncState(dataset: Dataset.sleep.rawValue)
            sleep.oldestSynced = CalendarDate("2006-01-01")
            sleep.dataFloor = CalendarDate("2024-07-12")
            sleep.backfillDone = true
            try sleep.save(db, now: Date())
            var weight = SyncState(dataset: Dataset.weight.rawValue)
            weight.oldestSynced = CalendarDate("2025-01-01")
            weight.dataFloor = CalendarDate("2025-02-03")
            try weight.save(db, now: Date())
            return try VaultStatus.load(db)
        }
        #expect(pending.dataStart == CalendarDate("2024-07-12"))
        #expect(!pending.historyComplete(settings))

        let done = try await database.writer.write { db -> VaultStatus in
            var weight = try SyncState.load(db, dataset: .weight)
            weight.dataFloor = CalendarDate("2024-05-13")
            weight.backfillDone = true
            try weight.save(db, now: Date())
            return try VaultStatus.load(db)
        }
        #expect(done.dataStart == CalendarDate("2024-05-13"))
        #expect(done.historyComplete(settings))
        #expect(!done.historyComplete(Settings()))
    }
}
