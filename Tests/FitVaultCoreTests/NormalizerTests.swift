import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Normalizers")
struct NormalizerTests {
    @Test("Weight entries are converted from grams and replace the range")
    func weight() async throws {
        let database = try AppDatabase.inMemory()
        let day = CalendarDate("2026-12-10")!
        let summary: JSONValue = [
            "summaryDate": "2026-12-10",
            "allWeightMetrics": [
                ["samplePk": 1, "date": 1_765_360_800_000, "timestampGMT": 1_765_360_800_000, "calendarDate": "2026-12-10", "weight": 72_450.0, "bmi": 22.4, "sourceType": "MANUAL"],
            ],
        ]
        try await database.writer.write { db in
            try db.upsert("weight", [("ts_gmt", 1), ("date", "2026-12-09"), ("weight_kg", 70.0)], conflict: ["ts_gmt"])
            let count = try Normalize.weight(db, [RawItem(key: "2026-12-10", date: day, json: summary)], from: CalendarDate("2026-12-01")!, to: day)
            #expect(count == 1)
        }
        let rows = try await database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM weight").map { row -> String in
                let kilograms: Double = row["weight_kg"]
                let source: String = row["source"]
                let date: String = row["date"]
                return "\(date) \(kilograms) \(source)"
            }
        }
        #expect(rows == ["2026-12-10 72.45 MANUAL"])
    }

    @Test("Daily summaries map the v2 shape")
    func dailySummary() async throws {
        let database = try AppDatabase.inMemory()
        let day = CalendarDate("2026-12-10")!
        try await database.writer.write { db in
            _ = try Normalize.dailySummary(db, RawItem(key: day.description, date: day, json: dailySummaryItem(day, meaningful: true)))
        }
        let values = try await database.writer.read { db in
            try Row.fetchOne(db, sql: "SELECT steps, resting_hr, total_kcal FROM daily_summary").map { row -> [Int] in
                [row["steps"], row["resting_hr"], row["total_kcal"]]
            }
        }
        #expect(values == [8000, 52, 2600])
    }

    @Test("Nights without sleep remove the stored row")
    func emptySleep() async throws {
        let database = try AppDatabase.inMemory()
        let day = CalendarDate("2026-12-10")!
        let night: JSONValue = [
            "calendarDate": "2026-12-10",
            "sleepTimeSeconds": 27000,
            "deepSleepSeconds": 5400,
            "sleepStartTimestampGMT": 1_765_321_200_000,
            "sleepEndTimestampGMT": 1_765_348_200_000,
            "sleepScores": ["overall": ["value": 82, "qualifierKey": "GOOD"]],
        ]
        try await database.writer.write { db in
            let count = try Normalize.sleep(db, RawItem(key: "2026-12-10", date: day, json: night))
            #expect(count == 1)
        }
        let score = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT score FROM sleep") }
        #expect(score == 82)
        try await database.writer.write { db in
            let count = try Normalize.sleep(db, RawItem(key: "2026-12-10", date: day, json: ["calendarDate": "2026-12-10", "sleepTimeSeconds": 0]))
            #expect(count == 0)
        }
        let rows = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sleep") }
        #expect(rows == 0)
    }

    @Test("Garmin food logs fill the nutrition tables")
    func nutrition() async throws {
        let database = try AppDatabase.inMemory()
        let log: JSONValue = [
            "dailyNutritionContent": ["calories": 2800, "protein": 150, "carbs": 320, "fat": 90],
            "dailyNutritionGoals": ["calories": 3000, "protein": 160],
            "mealDetails": [
                ["meal": ["mealName": "Breakfast"], "loggedFoods": [["foodMetaData": ["foodName": "Oats"], "servingQty": 1, "nutritionContent": ["calories": 400, "protein": 15]]]],
            ],
        ]
        try await database.writer.write { db in
            let count = try Normalize.nutrition(db, CalendarDate("2026-12-10")!, log)
            #expect(count == 2)
        }
        let kcal = try await database.writer.read { try Double.fetchOne($0, sql: "SELECT kcal FROM v_nutrition_daily WHERE date = '2026-12-10'") }
        #expect(kcal == 2800)
    }
}
