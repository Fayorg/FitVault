import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

struct Harness {
    let database: AppDatabase
    let tools: VaultTools

    init(sqlTimeout: TimeInterval = 5, settings: Settings = Settings()) throws {
        database = try AppDatabase.inMemory()
        let noon = CalendarDate("2026-12-16")!.startOfDay(in: TimeZone(identifier: "UTC")!).addingTimeInterval(12 * 3600)
        tools = VaultTools(reader: database.writer, writer: database.writer, timeZone: TimeZone(identifier: "UTC")!, sqlTimeout: sqlTimeout, settings: { settings }, clock: { noon })
    }

    func seed() async throws {
        try await database.writer.write { db in
            for (offset, weight) in [72.0, 72.2, 72.1, 72.4, 72.6, 72.5, 72.8, 73.0, 73.1, 73.0, 73.3, 73.4, 73.6, 73.5].enumerated() {
                let day = CalendarDate("2026-12-03")!.adding(days: offset)
                try db.execute(sql: "INSERT INTO weight (ts_gmt, date, weight_kg, source) VALUES (?, ?, ?, 'MANUAL')", arguments: [offset, day.description, weight])
                try db.execute(sql: "INSERT INTO daily_summary (date, steps, total_kcal, resting_hr) VALUES (?, ?, ?, ?)", arguments: [day.description, 8000 + offset, 2500, 52])
            }
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name, duration_s) VALUES (1, '2026-12-15', '2026-12-15T18:00:00', 'strength_training', 'Upper', 3600)")
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name, duration_s) VALUES (2, '2026-12-14', '2026-12-14T08:00:00', 'running', 'Easy run', 1800)")
        }
    }

    func call(_ name: String, _ arguments: [String: Value] = [:]) async throws -> (json: Any, isError: Bool) {
        let result = await tools.call(name, arguments: arguments)
        guard case .text(let text, _, _) = result.content.first else {
            Issue.record("No text content")
            return ("", true)
        }
        if result.isError == true {
            return (text, true)
        }
        return (try JSONSerialization.jsonObject(with: Data(text.utf8)), false)
    }
}

func rows(_ table: Any?) -> [[String: Any]] {
    guard let table = table as? [String: Any], let columns = table["columns"] as? [String], let rows = table["rows"] as? [[Any]] else {
        return []
    }
    return rows.map { Dictionary(uniqueKeysWithValues: zip(columns, $0)) }
}

@Suite("MCP tools")
struct VaultToolsTests {
    @Test("Tool names are unique and every schema is an object")
    func catalog() {
        let names = ToolCatalog.all.map(\.name)
        #expect(Set(names).count == names.count)
        for tool in ToolCatalog.all {
            #expect(tool.inputSchema.objectValue?["type"] == "object", "\(tool.name)")
            #expect(tool.description?.isEmpty == false)
        }
        #expect(ToolCatalog.readTools.allSatisfy { $0.annotations.readOnlyHint == true })
        #expect(ToolCatalog.writeTools.allSatisfy { $0.annotations.readOnlyHint == false })
    }

    @Test("The tool list stays small enough to send with every chat")
    func size() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        #expect(try encoder.encode([ToolCatalog.requestAccess] + ToolCatalog.all).count < 20_000)
    }

    @Test("Schemas only use the JSON Schema subset that Gemini and OpenAI clients accept")
    func portableSchemas() {
        let keywords: Set<String> = ["type", "description", "enum", "items", "properties", "required"]
        let types: Set<String> = ["object", "string", "integer", "number", "boolean", "array"]
        func check(_ schema: Value, _ path: String) {
            guard let object = schema.objectValue else {
                Issue.record("\(path) is not an object")
                return
            }
            for key in object.keys where !keywords.contains(key) {
                Issue.record("\(path) uses '\(key)'")
            }
            guard let type = object["type"]?.stringValue, types.contains(type) else {
                Issue.record("\(path) has no supported type")
                return
            }
            if object["enum"] != nil {
                #expect(type == "string", "\(path) has an enum on a \(type)")
            }
            if type == "array" {
                guard let items = object["items"] else {
                    Issue.record("\(path) is an array without items")
                    return
                }
                check(items, path + "[]")
            }
            if type == "object" {
                let properties = object["properties"]?.objectValue ?? [:]
                for (name, property) in properties {
                    check(property, path + "." + name)
                }
                for name in object["required"]?.arrayValue ?? [] {
                    #expect(properties[name.stringValue ?? ""] != nil, "\(path) requires a missing property")
                }
            }
        }
        for tool in ToolCatalog.all + [ToolCatalog.requestAccess] {
            check(tool.inputSchema, tool.name)
        }
    }

    @Test("read_days returns one row per day with only the kinds asked for")
    func readDays() async throws {
        let harness = try Harness()
        try await harness.seed()
        let result = try await harness.call("read_days", ["data": ["weight", "activities", "steps"], "from": "2026-12-10", "to": "today"])
        #expect(!result.isError)
        let days = rows(result.json)
        #expect(days.count == 7)
        #expect(days.first?["date"] as? String == "2026-12-10")
        #expect(days.last?["date"] as? String == "2026-12-16")
        #expect(days.first?["weight_kg"] as? Double == 73.0)
        #expect(days.first?["weight_avg7_kg"] != nil)
        #expect(days.last?["steps"] as? Int == 8013)
        #expect(days.first { $0["date"] as? String == "2026-12-14" }?["activities"] as? String == "running")
        #expect(days.first?.keys.contains("resting_hr") == false)
        #expect(days.first?.keys.contains("sleep_h") == false)
        let every = try await harness.call("read_days", ["data": .array(VaultTools.comparable.map { .string($0.rawValue) })])
        #expect(!every.isError)
        #expect(rows(every.json).count == 7)
    }

    @Test("read_days by week adds up and averages whole weeks")
    func readWeeks() async throws {
        let harness = try Harness()
        try await harness.seed()
        _ = try await harness.call("log_strength", ["exercise": "Squat", "sets": [["reps": 5, "weight_kg": 100], ["reps": 5, "weight_kg": 100]]])
        _ = try await harness.call("log_meal", ["description": "Rice", "kcal": 700])
        let result = try await harness.call("read_days", ["data": .array(VaultTools.comparable.map { .string($0.rawValue) }), "by": "week", "from": "2026-12-09"])
        #expect(!result.isError, "\(result.json)")
        let weeks = rows(result.json)
        #expect(weeks.map { $0["week_start"] as? String } == ["2026-12-07", "2026-12-14"])
        let last = try #require(weeks.last)
        #expect(last["sessions"] as? Int == 2)
        #expect(last["strength_sessions"] as? Int == 1)
        #expect(last["training_min"] as? Double == 90)
        #expect(last["strength_volume_kg"] as? Double == 1000)
        #expect(last["avg_steps"] as? Double == 8012)
        #expect(last["avg_weight_kg"] as? Double == 73.5)
        #expect(last["weight_change_kg"] as? Double == 0.6)
        #expect(last["avg_kcal_eaten"] as? Double == 700)
        #expect(last["days_with_food"] as? Int == 1)
        #expect(weeks.first?["sessions"] as? Int == 0)
        #expect(weeks.first?["weight_change_kg"] is NSNull)
    }

    @Test("Heart rate, stress and steps come per day, and during the day when asked")
    func duringTheDay() async throws {
        let harness = try Harness()
        try await harness.seed()
        try await harness.database.writer.write { db in
            let start = Int(CalendarDate("2026-12-16")!.startOfDay(in: TimeZone(identifier: "UTC")!).timeIntervalSince1970) * 1000
            let bodies = [
                "heartRate": #"{"startTimestampGMT":"2026-12-16T00:00:00.0","heartRateValues":[[\#(start),50],[\#(start + 120_000),60],[\#(start + 240_000),null],[\#(start + 900_000),70]]}"#,
                "bodyBattery": #"{"startTimestampGMT":"2026-12-16T00:00:00.0","bodyBatteryValuesArray":[[\#(start),40],[\#(start + 3_600_000),55]]}"#,
                "hrvReadings": #"{"hrvReadings":[{"hrvValue":61,"readingTimeLocal":"2026-12-16T01:05:00.0"}]}"#,
            ]
            for (dataset, body) in bodies {
                try db.execute(sql: """
                    INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body)
                    VALUES (?, '2026-12-16', '2026-12-16', '', '', 200, 'x', ?)
                    """, arguments: [dataset, body])
            }
        }
        let week = try #require(try await harness.call("read_heart_rate").json as? [String: Any])
        #expect(rows(week["days"]).count == 7)
        #expect((week["average"] as? [String: Any])?["resting_hr"] as? Double == 52)
        #expect(week["during_day"] == nil)
        let heart = try #require(try await harness.call("read_heart_rate", ["during_day": true]).json as? [String: Any])
        let today = try #require((heart["during_day"] as? [[String: Any]])?.first)
        #expect(rows(today["heart_rate"]).map { $0["time"] as? String } == ["00:00", "00:15"])
        #expect(rows(today["heart_rate"]).first?["avg"] as? Int == 55)
        #expect(rows(today["heart_rate"]).first?["min"] as? Int == 50)
        #expect(rows(today["heart_rate"]).first?["max"] as? Int == 60)
        #expect(rows(today["hrv"]).first?["ms"] as? Int == 61)
        #expect(today["blood_oxygen"] as? String == "Nothing recorded for this day.")
        let stress = try #require(try await harness.call("read_stress", ["during_day": true, "every_min": 60]).json as? [String: Any])
        #expect(rows((stress["during_day"] as? [[String: Any]])?.first?["body_battery"]).map { $0["avg"] as? Int } == [40, 55])
        let steps = try #require(try await harness.call("read_steps", ["from": "today"]).json as? [String: Any])
        #expect(rows(steps["days"]).first?["steps"] as? Int == 8013)
        let quiet = try #require(try await harness.call("read_steps", ["during_day": true]).json as? [String: Any])
        #expect((quiet["during_day"] as? [[String: Any]])?.first?["steps"] as? String == "Nothing recorded for this day.")
        #expect(try await harness.call("read_heart_rate", ["during_day": true, "from": "2026-12-01"]).isError)
    }

    @Test("Weight reports the rate of change")
    func weight() async throws {
        let harness = try Harness()
        try await harness.seed()
        let result = try await harness.call("read_weight", ["from": "2026-12-03"])
        let summary = (result.json as? [String: Any])?["summary"] as? [String: Any]
        #expect((summary?["change_kg"] as? Double ?? 0) > 0)
        #expect((summary?["rate_kg_per_week"] as? Double ?? 0) > 0)
    }

    @Test("Activities can be filtered by type")
    func activities() async throws {
        let harness = try Harness()
        try await harness.seed()
        let result = try await harness.call("list_activities", ["type": "strength"])
        let list = rows(result.json)
        #expect(list.map { $0["id"] as? Int } == [1])
        let detail = try await harness.call("read_activity", ["id": 1])
        #expect(!detail.isError)
        let missing = try await harness.call("read_activity", ["id": 99])
        #expect(missing.isError)
    }

    @Test("Logged meals show up in the nutrition totals")
    func logMeal() async throws {
        let harness = try Harness()
        let first = try await harness.call("log_meal", ["description": "Oats, milk, whey", "kcal": 650, "protein_g": 45, "carbs_g": 80, "fat_g": 15, "meal": "breakfast"])
        #expect(!first.isError)
        _ = try await harness.call("log_meal", ["description": "Chicken rice", "kcal": 800, "protein_g": 55.5, "date": "today"])
        let log = try await harness.call("read_food")
        let totals = rows((log.json as? [String: Any])?["daily_totals"])
        #expect(totals.count == 1)
        #expect(totals.first?["kcal"] as? Double == 1450)
        #expect(totals.first?["protein_g"] as? Double == 100.5)
        let invalid = try await harness.call("log_meal", ["description": "x", "kcal": -5])
        #expect(invalid.isError)
    }

    @Test("Strength sets are numbered and summarized")
    func logStrength() async throws {
        let harness = try Harness()
        try await harness.seed()
        let logged = try await harness.call("log_strength", [
            "exercise": "Bench press",
            "activity_id": 1,
            "sets": [["reps": 8, "weight_kg": 60], ["reps": 6, "weight_kg": 65, "rpe": 8.5]],
        ])
        #expect(!logged.isError)
        _ = try await harness.call("log_strength", ["exercise": "Bench press", "sets": [["reps": 5, "weight_kg": 67.5]]])
        let log = try await harness.call("read_strength", ["exercise": "bench"])
        let sets = rows((log.json as? [String: Any])?["sets"])
        #expect(Set(sets.compactMap { $0["set_number"] as? Int }) == [1, 2, 3])
        let summary = rows((log.json as? [String: Any])?["summary"])
        #expect(summary.first?["best_weight_kg"] as? Double == 67.5)
        let empty = try await harness.call("log_strength", ["exercise": "Squat", "sets": []])
        #expect(empty.isError)
    }

    @Test("Goals of the same kind replace each other")
    func goals() async throws {
        let harness = try Harness()
        _ = try await harness.call("set_goal", ["kind": "bodyweight", "target": "78 kg", "target_date": "2027-08-31"])
        let second = try await harness.call("set_goal", ["kind": "Bodyweight", "target": "80 kg", "target_date": "2027-08-31"])
        #expect((second.json as? [String: Any])?["retired_goals"] as? Int == 1)
        #expect(rows(try await harness.call("read_goals").json).map { $0["target"] as? String } == ["80 kg"])
        #expect(rows(try await harness.call("read_goals", ["include_past": true]).json).map { $0["target"] as? String } == ["80 kg", "78 kg"])
    }

    @Test("Training plans can be created, updated and replaced")
    func training() async throws {
        let harness = try Harness()
        let created = try await harness.call("plan_training", ["sessions": [["date": "2026-12-17", "title": "Upper A"], ["date": "2026-12-19", "title": "Lower A"]]])
        let ids = ((created.json as? [String: Any])?["ids"] as? [Int]) ?? []
        #expect(ids.count == 2)
        let done = try await harness.call("update_training", ["id": .int(ids[0]), "status": "done", "status_notes": "Felt strong"])
        let changed = try #require(done.json as? [String: Any])
        #expect(changed["id"] as? Int == ids[0])
        #expect(changed["changed"] as? [String: String] == ["status": "done", "status_notes": "Felt strong"])
        let bad = try await harness.call("update_training", ["id": .int(ids[0]), "status": "maybe"])
        #expect(bad.isError)
        let replaced = try await harness.call("plan_training", ["sessions": [["date": "2026-12-17", "title": "Upper B"], ["date": "2026-12-19", "title": "Lower B"]], "replace_existing": true])
        #expect((replaced.json as? [String: Any])?["replaced"] as? Int == 1)
    }

    @Test("Grocery lists are stored against the Monday of the week")
    func grocery() async throws {
        let harness = try Harness()
        let saved = try await harness.call("save_grocery_list", ["items_md": "- Oats\n- Eggs"])
        #expect((saved.json as? [String: Any])?["week_start"] as? String == "2026-12-14")
    }

    @Test("Only coaching rows can be deleted")
    func delete() async throws {
        let harness = try Harness()
        try await harness.seed()
        let note = try await harness.call("add_note", ["text": "Left shoulder a bit sore", "tags": "injury"])
        let id = (note.json as? [String: Any])?["id"] as? Int ?? 0
        let deleted = try await harness.call("delete_entry", ["table": "note", "id": .int(id)])
        #expect(!deleted.isError)
        let again = try await harness.call("delete_entry", ["table": "note", "id": .int(id)])
        #expect(again.isError)
        let garmin = try await harness.call("delete_entry", ["table": "activity", "id": 1])
        #expect(garmin.isError)
    }

    @Test("run_sql only runs single read-only SELECT statements")
    func runSQL() async throws {
        let harness = try Harness()
        try await harness.seed()
        let ok = try await harness.call("run_sql", ["sql": "SELECT date, weight_kg FROM weight ORDER BY date", "limit": 3])
        let table = ok.json as? [String: Any]
        #expect(rows(table).count == 3)
        #expect(table?["truncated"] as? Bool == true)
        for sql in ["DELETE FROM weight", "SELECT 1; DELETE FROM weight", "WITH x AS (SELECT 1) DELETE FROM weight", "PRAGMA writable_schema = 1", "ATTACH DATABASE 'x.db' AS x"] {
            let result = try await harness.call("run_sql", ["sql": .string(sql)])
            #expect(result.isError, "\(sql)")
        }
        let count = try await harness.database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM weight") }
        #expect(count == 14)
    }

    @Test("Overview and schema describe the vault")
    func overview() async throws {
        let harness = try Harness()
        try await harness.seed()
        let overview = try await harness.call("vault_overview")
        let object = overview.json as? [String: Any]
        #expect(object?["today"] as? String == "2026-12-16")
        #expect(object?["weekday"] as? String == "Wednesday")
        let schema = try await harness.call("describe_schema")
        let tables = (schema.json as? [String: Any])?["tables"] as? [String: [String: Any]]
        #expect(tables?["v_week"] != nil)
        #expect(tables?["weight"]?["data"] as? [String] == ["weight"])
        #expect((tables?["daily_summary"]?["columns"] as? [String: [String]])?["any"] == ["date TEXT", "includes_wellness INTEGER", "includes_activity INTEGER", "source TEXT"])
        #expect(QueryTables.hidden.allSatisfy { tables?[$0] == nil })
        let data = try #require(object?["data"] as? [String: Any])
        #expect((data["weight"] as? [String: Any])?["days"] as? Int == 14)
        #expect((data["weight"] as? [String: Any])?["last"] as? String == "2026-12-16")
        #expect((data["steps"] as? [String: Any])?["days"] as? Int == 14)
        #expect((data["sleep"] as? [String: Any])?["days"] as? Int == 0)
        #expect(data["goals"] == nil)
    }

    @Test("15-minute steps are described, covered and summed per day")
    func stepsInterval() async throws {
        let harness = try Harness()
        try await harness.database.writer.write { db in
            let start = CalendarDate("2026-12-13")!.startOfDay(in: TimeZone(identifier: "UTC")!).addingTimeInterval(-3600)
            for index in 0..<96 {
                let from = start.addingTimeInterval(TimeInterval(index * 900))
                try db.execute(
                    sql: "INSERT INTO steps_interval (date, start_gmt, end_gmt, start_local, end_local, steps) VALUES ('2026-12-13', ?, ?, ?, ?, ?)",
                    arguments: [Timestamp.iso(from), Timestamp.iso(from.addingTimeInterval(900)), "local-\(index)", "local-\(index + 1)", index < 4 ? 100 : 0]
                )
            }
        }
        let schema = try await harness.call("describe_schema")
        let object = schema.json as? [String: Any]
        #expect((object?["tables"] as? [String: Any])?["steps_interval"] != nil)
        #expect((object?["notes"] as? [String: Any])?["steps_interval"] != nil)
        let overview = try await harness.call("vault_overview")
        let coverage = ((overview.json as? [String: Any])?["data"] as? [String: Any])?["steps_during_day"] as? [String: Any]
        #expect(coverage?["days"] as? Int == 1)
        let curve = try await harness.call("read_steps", ["during_day": true, "from": "2026-12-13", "to": "2026-12-13"])
        let quarters = ((curve.json as? [String: Any])?["during_day"] as? [[String: Any]])?.first
        #expect(rows(quarters?["steps"]).map { $0["steps"] as? Int } == [100, 100, 100, 100])
        let sums = try await harness.call("run_sql", ["sql": "SELECT date, SUM(steps) AS steps FROM steps_interval GROUP BY date"])
        #expect(rows(sums.json).first?["steps"] as? Int == 400)
    }

    @Test("Sleep stages show each night's timeline and explain nights without one")
    func sleepStages() async throws {
        var settings = Settings()
        settings.connectWebEnabled = true
        let harness = try Harness(settings: settings)
        try await harness.database.writer.write { db in
            for night in ["2026-10-01", "2026-12-14", "2026-12-15", "2026-12-16"] {
                try db.execute(sql: "INSERT INTO sleep (date, start_local, end_local, duration_s, score) VALUES (?, ?, ?, 27000, 80)", arguments: [night, night + "T00:20:00", night + "T07:50:00"])
            }
            for night in ["2026-10-01", "2026-12-15"] {
                try db.execute(sql: """
                    INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body)
                    VALUES ('sleepStages', ?, ?, '2026-12-16T08:00:00Z', '2026-12-16T08:00:00Z', 200, 'x', '{}')
                    """, arguments: [night, night])
            }
            let segments: [(String, String, String, Int)] = [
                ("light", "00:20", "00:31", 660), ("deep", "00:31", "01:19", 2880), ("awake", "01:19", "01:20", 60), ("rem", "01:20", "01:40", 1200),
            ]
            for (stage, from, to, seconds) in segments {
                try db.execute(
                    sql: "INSERT INTO sleep_stage (date, start_gmt, end_gmt, start_local, end_local, stage, duration_s) VALUES ('2026-12-16', ?, ?, ?, ?, ?, ?)",
                    arguments: ["2026-12-15T" + from, "2026-12-15T" + to, "2026-12-16T\(from):00", "2026-12-16T\(to):00", stage, seconds]
                )
            }
        }

        func stages(_ harness: Harness, _ arguments: [String: Value] = [:]) async throws -> [[String: Any]] {
            let result = try await harness.call("read_sleep", arguments.merging(["stages": true]) { old, _ in old })
            return (result.json as? [String: Any])?["stages"] as? [[String: Any]] ?? []
        }

        let nights = try await stages(harness)
        #expect(nights.count == 1)
        let night = try #require(nights.first)
        #expect(night["date"] as? String == "2026-12-16")
        let stretches = rows(night["segments"])
        #expect(stretches.map { $0["stage"] as? String } == ["light", "deep", "awake", "rem"])
        #expect(stretches.first?["start"] as? String == "2026-12-16T00:20")
        #expect(stretches.first?["end"] as? String == "2026-12-16T00:31")
        #expect(stretches.first?["min"] as? Double == 11)
        let summary = night["summary"] as? [String: Any]
        #expect(summary?["first_deep_after_min"] as? Double == 11)
        #expect(summary?["first_rem_after_min"] as? Double == 60)
        #expect(summary?["awake_periods"] as? Int == 1)
        #expect(summary?["longest_sleep_min"] as? Double == 59)
        #expect(summary?["deep_min"] as? Double == 48)

        let three = try await stages(harness, ["from": "2026-12-14", "to": "2026-12-16"])
        #expect(three.map { $0["date"] as? String } == ["2026-12-14", "2026-12-15", "2026-12-16"])
        #expect((three.first?["missing"] as? String)?.hasPrefix("Not downloaded yet") == true)
        #expect((three[1]["missing"] as? String)?.contains("no stage timeline") == true)
        #expect(three[2]["missing"] == nil)

        let old = try await stages(harness, ["from": "2026-10-01", "to": "2026-10-01"]).first
        #expect((old?["missing"] as? String)?.contains("archived") == true)
        #expect((old?["missing"] as? String)?.contains("20 archived days a day") == true)

        #expect(try await harness.call("read_sleep", ["stages": true, "from": "2026-11-01", "to": "2026-12-16"]).isError)
        #expect(try await stages(harness, ["from": "2026-12-01", "to": "2026-12-01"]).isEmpty)

        let off = try Harness()
        try await off.database.writer.write { db in
            try db.execute(sql: "INSERT INTO sleep (date, duration_s) VALUES ('2026-12-16', 27000)")
        }
        let offNight = try await stages(off).first
        #expect((offNight?["missing"] as? String)?.contains("Connect web is off") == true)

        let sleep = try #require(try await harness.call("read_sleep", ["from": "2026-12-15"]).json as? [String: Any])
        #expect(rows(sleep["nights"]).map { $0["has_stages"] as? Int } == [0, 1])
        #expect(rows(sleep["nights"]).last?["sleep_h"] as? Double == 7.5)
        #expect(sleep["stages"] == nil)
        let overview = try await harness.call("vault_overview")
        let coverage = ((overview.json as? [String: Any])?["data"] as? [String: Any])?["sleep_stages"] as? [String: Any]
        #expect(coverage?["days"] as? Int == 1)
        let schema = try await harness.call("describe_schema")
        #expect(((schema.json as? [String: Any])?["notes"] as? [String: Any])?["sleep_stage"] != nil)
    }

    @Test("Slow queries are stopped by the timeout", .timeLimit(.minutes(2)))
    func sqlTimeout() async throws {
        let harness = try Harness(sqlTimeout: 0.3)
        let result = try await harness.call("run_sql", ["sql": "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT COUNT(*) FROM c"])
        #expect(result.isError)
        #expect((result.json as? String)?.contains("stopped") == true)
        let pragmaFunction = try await harness.call("run_sql", ["sql": "SELECT name FROM pragma_table_info('weight')"])
        #expect(!pragmaFunction.isError)
    }

    @Test("Plans, notes, profile and resources")
    func plansAndResources() async throws {
        let harness = try Harness()
        _ = try await harness.call("plan_training", ["sessions": [["date": "2026-12-18", "title": "Upper A"], ["date": "2027-03-01", "title": "Later"]]])
        #expect(rows(try await harness.call("read_training_plan").json).map { $0["title"] as? String } == ["Upper A"])
        _ = try await harness.call("plan_meals", ["meals": [["date": "tomorrow", "meal": "dinner", "title": "Pasta"]]])
        _ = try await harness.call("save_grocery_list", ["items_md": "- Oats"])
        let meals = try #require(try await harness.call("read_meal_plan").json as? [String: Any])
        #expect(rows(meals["meals"]).map { $0["title"] as? String } == ["Pasta"])
        #expect(rows(meals["grocery_lists"]).map { $0["items_md"] as? String } == ["- Oats"])
        _ = try await harness.call("add_note", ["text": "Sore knee", "tags": "Injury, knee"])
        _ = try await harness.call("add_note", ["text": "Good week", "tags": "checkin"])
        #expect(rows(try await harness.call("read_notes").json).map { $0["text"] as? String } == ["Good week", "Sore knee"])
        #expect(rows(try await harness.call("read_notes", ["tag": "injury"]).json).map { $0["text"] as? String } == ["Sore knee"])
        try await harness.database.writer.write { db in
            try db.execute(sql: "INSERT INTO profile (key, value, source, updated_at) VALUES ('height_cm', '180', 'test', '')")
            for (date, value) in [("2026-12-01", 50.0), ("2026-12-02", 50), ("2026-12-10", 51)] {
                try db.execute(sql: "INSERT INTO vo2max (date, sport, value) VALUES (?, 'running', ?)", arguments: [date, value])
            }
        }
        let profile = try #require(try await harness.call("read_profile").json as? [String: Any])
        #expect(rows(profile["profile"]).first?["value"] as? String == "180")
        #expect(rows(profile["vo2max"]).map { $0["since"] as? String } == ["2026-12-10", "2026-12-01"])
        #expect(try await harness.tools.resource("fitvault://schema").contains("strength_log"))
        #expect(FitVaultServer.resources.map(\.uri) == ["fitvault://schema"])
        await #expect(throws: (any Error).self) {
            _ = try await harness.tools.resource("fitvault://profile")
        }
    }

    @Test("The weekly check-in prompt defaults to the last full week")
    func prompt() throws {
        let today = CalendarDate("2026-12-16")!
        let result = try Prompts.get("weekly_checkin", arguments: nil, today: today)
        #expect(result.description?.contains("2026-12-07") == true)
        let explicit = try Prompts.get("weekly_checkin", arguments: ["week_start": "2026-12-10"], today: today)
        #expect(explicit.description?.contains("2026-12-07") == true)
        #expect(throws: (any Error).self) {
            try Prompts.get("daily_log", arguments: [:], today: today)
        }
    }

    @Test("The weekly check-in is also a tool, for apps that don't show prompts")
    func checkinTool() async throws {
        let harness = try Harness()
        let result = try await harness.call("weekly_checkin")
        #expect(!result.isError)
        let object = try #require(result.json as? [String: Any])
        #expect(object["week_start"] as? String == "2026-12-07")
        #expect(object["week_end"] as? String == "2026-12-13")
        let instructions = try #require(object["instructions"] as? String)
        #expect(instructions.contains("2026-12-07 to 2026-12-13"))
        #expect(instructions.contains("read_goals"))
        let explicit = try await harness.call("weekly_checkin", ["week_start": "today"])
        #expect((explicit.json as? [String: Any])?["week_start"] as? String == "2026-12-14")
        #expect(try await harness.call("weekly_checkin", ["week_start": "soon"]).isError)
    }
}
