import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

@Suite("Queries see only what was allowed")
struct QueryCopyTests {
    static let days = ["2026-10-01", "2026-12-10", "2026-12-30"].map { CalendarDate($0)! }
    static let december = DayRange(first: CalendarDate("2026-12-01")!, last: CalendarDate("2026-12-16")!)

    func filledVault() async throws -> Harness {
        let harness = try Harness()
        try await harness.database.writer.write { db in
            for (index, day) in Self.days.enumerated() {
                let id = index + 1
                for table in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") where !QueryTables.hidden.contains(table) {
                    let columns = try #require(QueryTables.vaultColumns[table])
                    let values = columns.map { column -> DatabaseValue in
                        switch QueryTable.name(of: column) {
                        case "date", "start_date", "end_date": return day.description.databaseValue
                        case "week_start": return day.monday.description.databaseValue
                        case "status" where table == "training_plan": return "planned".databaseValue
                        case _ where column.hasSuffix("TEXT"): return "text \(day)".databaseValue
                        default: return id.databaseValue
                        }
                    }
                    try db.execute(sql: "INSERT INTO \(table) VALUES (\(values.map { _ in "?" }.joined(separator: ", ")))", arguments: StatementArguments(values))
                }
                for dataset in Dataset.allCases.map(\.rawValue) + ["activity_details", "activity_workouts"] where dataset != "wellnessActivities" {
                    let isActivity = dataset.hasPrefix("activit") && dataset != "activityTypes"
                    try Self.insert(db, dataset, key: isActivity ? "\(id)" : day.description, date: isActivity ? nil : day, body: #"{"from":"\#(dataset) \#(day)"}"#)
                }
            }
            let items = Self.days.map { #"{"activityUuid":{"uuid":"\#($0)"},"calendarDate":"\#($0)","activityName":"Breathing \#($0)"}"# }
            for key in ["2026-01-01..2026-12-31", "2026-02-01..2026-12-31"] {
                try Self.insert(db, "wellnessActivities", key: key, date: nil, body: "[\(items.joined(separator: ","))]")
            }
            try Self.insert(db, "wellnessActivities", key: "broken", date: nil, body: "<html>")
            try Self.insert(db, "sleep", key: "2026-12-01..2026-12-31", date: nil, body: "every night at once")
        }
        return harness
    }

    static func insert(_ db: Database, _ dataset: String, key: String, date: CalendarDate?, body: String) throws {
        try db.execute(
            sql: "INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body) VALUES (?, ?, ?, 'x', 'x', 200, 'x', ?)",
            arguments: [dataset, key, date?.description, Data(body.utf8)]
        )
    }

    @Test("Each table gives only the days of the period, or all of it when it has no dates", arguments: QueryTables.all.map(\.name))
    func period(table: String) async throws {
        let harness = try await filledVault()
        let isDated = try #require(QueryTables.byName[table]).kinds.allSatisfy(\.isDated)
        let result = try await harness.call("run_sql", ["sql": .string("SELECT * FROM \(table)")])
        #expect(!result.isError, "\(result.json)")
        #expect(rows(result.json).count == (isDated ? 1 : 3))
        if isDated {
            let text = String(describing: result.json)
            #expect(!text.contains("2026-10-01") && !text.contains("2026-12-30"), "\(text)")
        }
        let later = try await harness.call("run_sql", ["sql": .string("SELECT * FROM \(table)"), "from": "2026-12-20", "to": "2026-12-31"])
        #expect(rows(later.json).count == (isDated ? 1 : 3))
        let none = try await harness.call("run_sql", ["sql": .string("SELECT * FROM \(table)"), "from": "2026-11-01", "to": "2026-11-20"])
        #expect(rows(none.json).count == (isDated ? 0 : 3))
    }

    @Test("Only the tables and columns the query reads are copied")
    func copiesNothingElse() async throws {
        let harness = try await filledVault()
        let query = try QueryCopy(sql: "SELECT steps FROM daily_summary WHERE date IN (SELECT date FROM raw_sleep)", range: Self.december)
        _ = try await query.run(on: harness.database.writer, today: harness.tools.today, showsLocation: false, limit: 10)
        try await query.database.read { db in
            for table in QueryTables.all {
                let filled = try table.columnNames.filter { try Int.fetchOne(db, sql: "SELECT COUNT(\($0)) FROM \(table.name)") != 0 }
                #expect(Set(filled) == ["daily_summary": ["date", "steps"], "raw_sleep": ["date"]][table.name, default: []], "\(table.name)")
            }
        }
    }

    @Test("Every table, view, mixed column and kind of original data is covered or left out on purpose")
    func everythingHasAKind() async throws {
        let harness = try Harness()
        let names = try await harness.database.writer.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")
        }
        #expect(Set(names) == Set(QueryTables.all.map(\.name)).filter { !$0.hasPrefix("raw_") }.union(QueryTables.hidden))
        for table in QueryTables.all where table.kinds.count > 1 && !table.columnKinds.isEmpty {
            let open = Set(table.columnNames).subtracting(table.columnKinds.keys)
            #expect(open == (table.name == "v_week" ? ["week_start"] : ["date", "source", "includes_wellness", "includes_activity"]), "\(table.name)")
            #expect(Set(table.columnKinds.keys).isSubset(of: table.columnNames), "\(table.name)")
        }
        for dataset in Dataset.allCases where ![.weightGoals, .activityTypes].contains(dataset) {
            #expect(QueryTables.all.contains { $0.source.contains("'\(dataset.rawValue)'") }, "\(dataset)")
        }
        #expect(QueryTables.all.allSatisfy { !$0.columns.isEmpty })
    }

    @Test("A query asks for the data behind it", arguments: [
        ("SELECT 1", []),
        ("SELECT name FROM sqlite_master", []),
        ("SELECT * FROM pragma_table_info('sleep')", []),
        ("SELECT value FROM json_each('[1,2]')", []),
        ("SELECT COUNT(*) FROM sleep", [.sleep]),
        ("SELECT * FROM v_weight_daily", [.weight]),
        ("SELECT date FROM weight WHERE date IN (SELECT date FROM sleep)", [.sleep, .weight]),
        ("SELECT (SELECT MAX(kcal) FROM meal_log)", [.food]),
        ("WITH RECURSIVE days(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM days WHERE n < 5) SELECT n, (SELECT steps FROM daily_summary LIMIT 1) FROM days", [.steps]),
        ("WITH nights AS (SELECT * FROM sleep) SELECT * FROM nights", [.sleep]),
        ("SELECT date FROM hrv UNION SELECT date FROM activity", [.heartRate, .activities]),
        ("SELECT * FROM exercise_set JOIN activity", [.activities, .strengthSets]),
        ("SELECT * FROM activity_file", [.activityDetails]),
        ("SELECT * FROM v_week", [.sleep, .heartRate, .steps, .weight, .activities, .strengthSets, .food]),
        ("SELECT week_start, avg_sleep_h FROM v_week WHERE avg_steps > 5000", [.sleep, .steps]),
        ("SELECT date, stress_avg, steps FROM daily_summary", [.stress, .steps]),
        ("SELECT date FROM daily_summary WHERE resting_hr > 60", [.heartRate]),
        ("SELECT hydration_ml FROM daily_summary", [.food]),
        ("SELECT COUNT(*) FROM daily_summary", [.heartRate, .stress, .steps, .food]),
        ("SELECT date FROM daily_summary", [.heartRate, .stress, .steps, .food]),
        ("SELECT rowid FROM daily_summary", [.heartRate, .stress, .steps, .food]),
        ("SELECT text FROM note WHERE text LIKE '%attach%'", [.notes]),
        ("SELECT * FROM meal_plan JOIN grocery_list", [.mealPlan]),
        ("SELECT value FROM vo2max", [.profile]),
        ("SELECT json_extract(body, '$.restingHeartRate') FROM raw_heart_rate", [.heartRate]),
        ("SELECT date FROM raw_daily_summaries", [.heartRate, .stress, .steps, .food]),
        ("SELECT date FROM raw_womens_health", [.womensHealth]),
    ] as [(String, [DataKind])])
    func kinds(sql: String, expected: [DataKind]) throws {
        let needs = try QueryCopy(sql: sql, range: Self.december).needs(showsLocation: true)
        #expect(needs.map(\.kind) == expected)
        #expect(needs.allSatisfy { $0.showsLocation == ($0.kind == .activityDetails || ($0.kind == .activities && sql.contains("* FROM exercise_set JOIN activity"))) })
    }

    @Test("Everything else doesn't exist for a query, and the answer says where to look", arguments: [
        "SELECT * FROM raw_payload", "SELECT * FROM main.raw_payload", "SELECT dataset FROM sync_state", "SELECT * FROM sync_run",
        "SELECT * FROM connect_web_restore", "SELECT * FROM grdb_migrations", "SELECT missing FROM weight",
    ])
    func missing(sql: String) async throws {
        let answer = try await filledVault().tools.answer("run_sql", arguments: ["sql": .string(sql)])
        #expect(answer.isError)
        #expect(answer.text.contains("describe_schema"), "\(answer.text)")
    }

    @Test("A query can't write, open files or run a second statement", arguments: [
        "SELECT 1; SELECT 2", "SELECT 1; ATTACH DATABASE 'x.db' AS x", "WITH x AS (SELECT 1) INSERT INTO note (text) SELECT 'a' FROM x", "VACUUM INTO 'x.db'", "SELECT load_extension('x')",
    ])
    func readsOnly(sql: String) async throws {
        #expect(await (try Harness()).tools.answer("run_sql", arguments: ["sql": .string(sql)]).isError)
    }

    @Test("Averages at the start of the period include the days before it")
    func averages() async throws {
        let harness = try Harness()
        try await harness.seed()
        let all = try await harness.database.writer.read {
            try Double.fetchOne($0, sql: "SELECT avg7_kg FROM v_weight_daily WHERE date = '2026-12-12'")
        }
        let result = try await harness.call("run_sql", ["sql": "SELECT date, avg7_kg FROM v_weight_daily ORDER BY date", "from": "2026-12-12"])
        #expect(rows(result.json).count == 5)
        let first = try #require(rows(result.json).first?["avg7_kg"] as? Double)
        #expect(abs(first - (try #require(all))) < 0.001)
    }

    @Test("Weeks are whole: the period starts on a Monday, and a week that isn't fully allowed is left out")
    func weeks() async throws {
        let harness = try Harness()
        try await harness.seed()
        func weeks(_ from: String, _ to: String) async throws -> [String?] {
            let result = try await harness.call("run_sql", ["sql": "SELECT week_start, avg_steps FROM v_week ORDER BY week_start", "from": .string(from), "to": .string(to)])
            return rows(result.json).map { $0["week_start"] as? String }
        }
        #expect(try await weeks("2026-12-09", "2026-12-16") == ["2026-12-07", "2026-12-14"])
        #expect(try await weeks("2026-12-09", "2026-12-15") == ["2026-12-07"])
        #expect(try await weeks("2026-12-09", "2026-12-13") == ["2026-12-07"])
        #expect(try await weeks("2026-12-09", "2026-12-12") == [])
        let needs = try QueryCopy(sql: "SELECT avg_steps FROM v_week", range: DayRange(first: CalendarDate("2026-12-09")!, last: CalendarDate("2026-12-16")!)).needs(showsLocation: false)
        #expect(needs == [DataNeed(.steps, .days(CalendarDate("2026-12-07")!, CalendarDate("2026-12-16")!))])
    }

    @Test("The answer names the period, and very long values are cut")
    func answer() async throws {
        let harness = try Harness()
        try await harness.database.writer.write { db in
            try Self.insert(db, "heartRate", key: "2026-12-16", date: harness.tools.today, body: "\"" + String(repeating: "a", count: 60_000) + "\"")
        }
        let result = try #require(try await harness.call("run_sql", ["sql": "SELECT body, length(body) AS length FROM raw_heart_rate"]).json as? [String: Any])
        #expect(result["from"] as? String == "2026-11-17")
        #expect(result["to"] as? String == "2026-12-16")
        #expect(rows(result).first?["body"] as? String == "<60002 bytes>")
        #expect(rows(result).first?["length"] as? Int == 60002)
    }
}
