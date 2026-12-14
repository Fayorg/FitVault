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
            "strength_log", "v_weight_daily", "v_nutrition_daily", "v_week",
        ] {
            #expect(names.contains(name), "missing \(name)")
        }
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
}
