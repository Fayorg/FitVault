import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

private final class TracedStatements: @unchecked Sendable {
    private let lock = NSLock()
    private var statements: [String] = []

    func add(_ sql: String) {
        lock.withLock { statements.append(sql) }
    }

    func take() -> [String] {
        lock.withLock {
            defer { statements = [] }
            return statements
        }
    }
}

private func day(_ text: String) -> CalendarDate {
    CalendarDate(text)!
}

@Suite("What a tool call asks for")
struct ToolAccessTests {
    static let reads: [String: [String: Value]] = [
        "vault_overview": [:],
        "read_sleep": ["stages": true, "from": "2026-12-10"],
        "read_heart_rate": ["during_day": true],
        "read_stress": ["during_day": true],
        "read_steps": ["during_day": true],
        "read_weight": [:],
        "list_activities": [:],
        "read_activity": ["id": 1],
        "read_strength": [:],
        "read_food": [:],
        "read_goals": ["include_past": true],
        "read_training_plan": [:],
        "read_meal_plan": [:],
        "read_notes": ["tag": "injury"],
        "read_profile": [:],
        "read_days": ["data": ["sleep", "weight"]],
        "weekly_checkin": [:],
        "describe_schema": [:],
        "run_sql": ["sql": "SELECT * FROM weight"],
    ]

    static let silent = ["vault_overview", "describe_schema", "weekly_checkin"]

    static let payloads: [String: DataKind] = [
        "heartRate": .heartRate, "hrvReadings": .heartRate, "spo2": .heartRate, "bodyBattery": .stress, "sleepStages": .sleep, "heartRateZones": .profile,
    ]

    static let changes: [String: [String: Value]] = [
        "log_meal": ["description": "Oats", "kcal": 650, "protein_g": 45.5, "fiber_g": 6, "meal": "breakfast"],
        "log_strength": ["exercise": "Bench press", "sets": [["reps": 5, "weight_kg": 80], ["reps": 5, "weight_kg": 82.5]]],
        "set_goal": ["kind": "bodyweight", "target": "75 kg", "target_date": "2027-03-01"],
        "plan_training": ["sessions": [["date": "tomorrow", "title": "Easy run"]]],
        "update_training": ["id": 1, "status": "done"],
        "plan_meals": ["meals": [["date": "today", "meal": "dinner", "title": "Pasta"]], "replace_existing": true],
        "save_grocery_list": ["items_md": "- Oats\n- Milk"],
        "add_note": ["text": "Slept badly"],
        "delete_entry": ["table": "note", "id": 1],
    ]

    func harness() async throws -> Harness {
        let harness = try Harness()
        try await harness.seed()
        try await harness.database.writer.write { db in
            try db.execute(sql: "INSERT INTO training_plan (id, date, title, created_at, updated_at) VALUES (1, '2026-12-17', 'Long run', '', '')")
            try db.execute(sql: "INSERT INTO note (id, date, text, created_at) VALUES (1, '2026-12-10', 'Old note', '')")
            try db.execute(sql: "INSERT INTO sleep (date, duration_s) VALUES ('2026-12-15', 27000)")
            try db.execute(sql: "INSERT INTO goal (id, kind, target, start_date, active, created_at) VALUES (1, 'bodyweight', '80 kg', '2026-11-01', 1, '')")
        }
        return harness
    }

    func headline(_ request: AccessRequest?) -> String? {
        request.map { AccessText(today: day("2026-12-16"), locale: Locale(identifier: "en_GB")).headline($0) }
    }

    func lines(_ request: AccessRequest?) -> [String] {
        let text = AccessText(today: day("2026-12-16"), locale: Locale(identifier: "en_GB"))
        return request.map { text.lines($0).map { [$0.text, $0.detail].compactMap { $0 }.joined(separator: " | ") } } ?? []
    }

    @Test("Every tool is known, and every tool that writes asks for the change")
    func everyTool() async throws {
        #expect(Set(ToolCatalog.readTools.map(\.name)) == Set(Self.reads.keys))
        #expect(Set(ToolCatalog.writeTools.map(\.name)) == Set(Self.changes.keys))
        let harness = try await harness()
        for (name, arguments) in Self.reads {
            let request = try await harness.tools.access(to: name, arguments: arguments)
            #expect(request?.isChange != true, "\(name)")
            #expect((request == nil) == Self.silent.contains(name), "\(name)")
            if case .read(let needs, _, _, _) = request, !["read_days", "run_sql"].contains(name) {
                #expect(needs.count == 1, "\(name)")
            }
        }
        for (name, arguments) in Self.changes {
            let request = try await harness.tools.access(to: name, arguments: arguments)
            #expect(request?.isChange == true, "\(name)")
        }
        await #expect(throws: ToolError.self) {
            _ = try await harness.tools.access(to: "new_tool", arguments: [:])
        }
    }

    @Test("A tool never touches a kind of data it didn't ask for")
    func tablesMatchTheQuestion() async throws {
        let harness = try await harness()
        let statements = TracedStatements()
        try await harness.database.writer.write { db in
            db.trace { event in
                if case .statement(let statement) = event {
                    statements.add(statement.expandedSQL)
                }
            }
        }
        var calls = Self.reads.map { ($0.key, $0.value) }.filter { !Self.silent.contains($0.0) }
        for kind in VaultTools.comparable {
            calls += ["day", "week"].map { ("read_days", ["data": [.string(kind.rawValue)], "by": .string($0)]) }
        }
        for (name, arguments) in calls {
            let request = try await harness.tools.access(to: name, arguments: arguments)
            _ = statements.take()
            let answer = await harness.tools.answer(name, arguments: arguments)
            #expect(!answer.isError, "\(name): \(answer.text)")
            let sql = statements.take().filter { $0.uppercased().hasPrefix("SELECT") || $0.uppercased().hasPrefix("WITH") }
            #expect(!sql.isEmpty, "\(name)")
            guard case .read(let needs, _, _, _) = request else {
                Issue.record("\(name) asks for nothing")
                continue
            }
            for statement in sql {
                let used = try await harness.database.writer.read { try Self.kinds(of: statement, $0) }
                let allowed = needs.map(\.kind) + Self.alsoReads(name, statement)
                #expect(Set(used).subtracting(allowed).isEmpty, "\(name) \(arguments) reads \(used): \(statement)")
            }
        }
    }

    static func alsoReads(_ tool: String, _ sql: String) -> [DataKind] {
        switch tool {
        case "read_activity" where sql.contains(/WHERE (activity_)?id = 1\b/):
            return [.activities, .strengthSets]
        case "read_strength" where sql.contains("SELECT a.date, e.") && sql.matches(of: /\ba\.(\w+)/).allSatisfy({ ["date", "id"].contains($0.1) }):
            return [.activities]
        default:
            return []
        }
    }

    static func kinds(of sql: String, _ db: Database) throws -> [DataKind] {
        let payload = sql.firstMatch(of: /FROM raw_payload WHERE dataset = '(\w+)'/)
        if let payload, sql.components(separatedBy: "FROM ").count == 2 || sql.hasPrefix("SELECT EXISTS(SELECT 1 FROM raw_payload"), let kind = payloads[String(payload.1)] {
            return [kind]
        }
        let kinds = QueryTables.kinds(of: try db.makeStatement(sql: sql))
        guard kinds.isEmpty || !sql.contains("FROM profile WHERE key = 'time_zone'") else {
            return []
        }
        return kinds
    }

    @Test("What a tool writes is of the kind it asks about")
    func changedTables() async throws {
        let harness = try await harness()
        let statements = TracedStatements()
        try await harness.database.writer.write { db in
            db.trace { event in
                if case .statement(let statement) = event {
                    statements.add(statement.expandedSQL)
                }
            }
        }
        for (name, arguments) in Self.changes {
            guard case .change(let change) = try await harness.tools.access(to: name, arguments: arguments) else {
                Issue.record("\(name) asks for nothing")
                continue
            }
            #expect(change.deletes == ["delete_entry", "plan_meals"].contains(name), "\(name)")
            _ = statements.take()
            let answer = await harness.tools.answer(name, arguments: arguments)
            #expect(!answer.isError, "\(name): \(answer.text)")
            let tables = statements.take().compactMap { $0.firstMatch(of: /^(?:INSERT INTO|UPDATE|DELETE FROM) (\w+)/).map { String($0.1) } }
            #expect(!tables.isEmpty, "\(name)")
            for table in tables {
                #expect(QueryTables.kinds[table] == [change.kind], "\(name) writes \(table)")
            }
        }
    }

    @Test("Every column of the daily summary has a kind or is shared")
    func dailySummaryColumns() async throws {
        let harness = try Harness()
        let columns = try await harness.database.writer.read { Set(try $0.columns(in: "daily_summary").map(\.name)) }
        #expect(columns == Set(QueryTables.dailySummaryColumns.keys).union(QueryTables.dailySummaryShared))
        #expect(Set(QueryTables.dailySummaryColumns.values) == Set(try #require(QueryTables.kinds["daily_summary"])))
    }

    @Test("Every kind can be asked for, and has its own tool")
    func everyKind() {
        #expect(Set(VaultTools.kinds.values).union([.everything]) == Set(DataKind.allCases))
        #expect(Set(ToolCatalog.requestable).union(["everything", "activity_details"]) == Set(DataKind.allCases.map(\.rawValue)))
        #expect(VaultTools.dayColumns.keys.count == VaultTools.comparable.count)
        for tool in VaultTools.kinds.keys {
            #expect(ToolCatalog.readTools.contains { $0.name == tool }, "\(tool)")
        }
    }

    @Test("Every table and view of a new vault has a kind")
    func everyTableHasAKind() async throws {
        let harness = try Harness()
        let names = try await harness.database.writer.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")
        }
        #expect(!names.isEmpty)
        #expect(names.filter { QueryTables.kinds[$0] == nil } == [])
    }

    @Test("Questions name the data and the days", arguments: [
        ("read_sleep", ["from": "today"], "see your sleep from last night"),
        ("read_sleep", ["from": "yesterday", "to": "yesterday"], "see your sleep from yesterday"),
        ("read_sleep", [:], "see your sleep from the last 7 nights"),
        ("read_sleep", ["stages": true], "see your sleep from yesterday"),
        ("read_sleep", ["stages": true, "from": "2026-12-01", "to": "2026-12-01"], "see your sleep from 1 Dec"),
        ("read_heart_rate", [:], "see your heart rate and HRV from the last 7 days"),
        ("read_heart_rate", ["during_day": true], "see your heart rate and HRV from today"),
        ("read_stress", ["from": "yesterday"], "see your stress and Body Battery from the last 2 days"),
        ("read_steps", ["from": "today"], "see your steps and calories burned from today"),
        ("read_weight", ["from": "2025-12-01", "to": "2026-01-31"], "see your weight and body composition from 1 Dec 2025 to 31 Jan"),
        ("list_activities", [:], "see your activity list from the last 30 days"),
        ("read_activity", ["id": 1], "see all details of “Upper” from yesterday"),
        ("read_strength", ["from": "today"], "see your strength sets from today"),
        ("read_goals", [:], "see your goals"),
        ("read_profile", [:], "see your profile and fitness level"),
        ("read_training_plan", [:], "see your training plan for 9 Dec to 30 Dec"),
        ("read_meal_plan", ["from": "tomorrow", "to": "tomorrow"], "see your meal plan and grocery lists for tomorrow"),
        ("read_notes", ["from": "2026-12-15"], "see your notes from the last 2 days"),
        ("read_food", ["from": "today"], "see your food and water from today"),
        ("read_days", ["data": ["food"]], "see your food and water from the last 7 days"),
        ("read_days", ["data": ["weight"], "by": "week", "from": "2026-12-10"], "see your weight and body composition from the last 10 days"),
        ("read_days", ["data": ["food", "sleep"]], "see 2 kinds of your data"),
        ("run_sql", ["sql": "SELECT kcal FROM nutrition_daily"], "run its own query on your food and water from any date"),
        ("run_sql", ["sql": "SELECT name FROM workout_step"], "run its own query on your activity details from any date"),
        ("run_sql", ["sql": "SELECT target FROM goal"], "run its own query on your goals"),
        ("run_sql", ["sql": "SELECT steps FROM daily_summary"], "run its own query on your steps and calories burned from any date"),
        ("run_sql", ["sql": "SELECT * FROM daily_summary"], "run its own query on 4 kinds of your data"),
        ("run_sql", ["sql": "SELECT * FROM raw_payload"], "run its own query on everything in your vault from any date"),
        ("request_access", ["data": [["kind": "sleep", "from": "today"]]], "see your sleep from last night"),
        ("request_access", ["data": [["kind": "goals", "from": "today"]]], "see your goals"),
    ] as [(String, [String: Value], String)])
    func headlines(tool: String, arguments: [String: Value], expected: String) async throws {
        let harness = try await harness()
        #expect(headline(try await harness.tools.access(to: tool, arguments: arguments)) == expected)
    }

    @Test("Several kinds of data become a list, each with its own days")
    func severalKinds() async throws {
        let harness = try await harness()
        let days = try await harness.tools.access(to: "read_days", arguments: ["data": ["stress", "sleep"], "from": "2026-12-10"])
        #expect(headline(days) == "see 2 kinds of your data")
        #expect(lines(days) == ["Sleep | the last 7 nights", "Stress and Body Battery | the last 7 days"])
        let asked = try await harness.tools.access(to: "request_access", arguments: ["data": [
            ["kind": "goals"],
            ["kind": "weight", "from": "2026-11-17"],
            ["kind": "weight", "from": "2026-12-10"],
            ["kind": "sleep", "from": "2026-12-01", "to": "2026-12-02"],
            ["kind": "sleep", "from": "today"],
            ["kind": "training_plan"],
        ]])
        #expect(headline(asked) == "see 4 kinds of your data")
        #expect(lines(asked) == ["Sleep | 1 Dec to 2 Dec", "Sleep | last night", "Weight and body composition | the last 30 days", "Goals", "Training plan | 9 Dec to 30 Dec"])
    }

    @Test("The list opens no details, and the details of one activity open no other")
    func activities() async throws {
        let harness = try await harness()
        try await harness.database.writer.write { db in
            try db.execute(sql: "INSERT INTO activity (id, date, name) VALUES (7, '2026-12-15', 'Evening run')")
        }
        func access(_ name: String, _ arguments: [String: Value] = [:]) async throws -> AccessRequest {
            try #require(try await harness.tools.access(to: name, arguments: arguments))
        }
        let now = Date()
        let list = try await access("list_activities")
        let sets = try await access("read_strength")
        let upper = try await access("read_activity", ["id": 1])
        let zoomed = try await access("read_activity", ["id": 1, "max_points": 500])
        let run = try await access("read_activity", ["id": 7])
        func opened(_ choice: ApprovalChoice, _ request: AccessRequest) -> [Bool] {
            var book = ApprovalBook()
            book.record(choice, for: request, client: "a", name: "A", now: now)
            return [list, sets, upper, zoomed, run].map { book.standing(of: $0, client: "a", now: now) == .allowed }
        }
        for choice in [ApprovalChoice.allow, .allowForAnHour, .allowAlways] {
            #expect(opened(choice, list) == [true, false, false, false, false])
            #expect(opened(choice, sets) == [false, true, false, false, false])
        }
        #expect(opened(.allow, upper) == [false, false, true, true, false])
        #expect(opened(.allowForAnHour, upper) == [false, false, true, true, true])
        #expect(opened(.allowAlways, upper) == [false, false, true, true, true])
        #expect(opened(.allow, .read([DataNeed(.everything, .any)])) == [true, true, true, true, true])
    }

    @Test("Sharing GPS positions is part of the question about an activity")
    func location() async throws {
        let hidden = try await harness().tools.access(to: "read_activity", arguments: ["id": 1])
        let harness = try Harness(settings: Settings(shareLocationWithAI: true))
        try await harness.seed()
        let shown = try await harness.tools.access(to: "read_activity", arguments: ["id": 1])
        let text = AccessText(today: day("2026-12-16"))
        #expect(hidden.flatMap(text.includes)?.hasSuffix("GPS positions are left out.") == true)
        #expect(shown.flatMap(text.includes)?.hasSuffix("GPS positions are included if there are any.") == true)
        #expect(headline(hidden) == headline(shown))
        var book = ApprovalBook()
        let now = Date()
        book.record(.allow, for: try #require(hidden), client: "a", name: "A", now: now)
        #expect(book.standing(of: try #require(shown), client: "a", now: now) == .unknown)
        book.record(.allow, for: try #require(shown), client: "a", name: "A", now: now)
        #expect(book.standing(of: try #require(hidden), client: "a", now: now) == .allowed)
    }

    @Test("Changes show what will be written, replaced or deleted")
    func changeTexts() async throws {
        let harness = try await harness()
        func change(_ name: String, _ extra: [String: Value] = [:]) async throws -> [String] {
            let request = try await harness.tools.access(to: name, arguments: Self.changes[name]!.merging(extra) { $1 })
            return [headline(request) ?? ""] + lines(request)
        }
        func date(_ text: String) -> String {
            AccessText(today: day("2026-12-16")).calendarDay(day(text))
        }
        #expect(try await change("log_meal") == ["log a meal", "Oats", "650 kcal, 45.5 g protein, 6 g fiber", "breakfast, today"])
        #expect(try await change("log_strength") == ["log strength sets", "Bench press, today", "5 × 80 kg, 5 × 82.5 kg"])
        #expect(try await change("set_goal") == ["set a goal", "bodyweight: 75 kg by \(date("2027-03-01"))", "Replaces 80 kg"])
        #expect(try await change("plan_training") == ["plan a training session", "tomorrow: Easy run"])
        #expect(try await change("plan_meals") == ["plan a meal", "Deletes the meals already planned on these days", "today, dinner: Pasta"])
        #expect(try await change("update_training") == ["change a training session", "tomorrow: Long run", "Status: done"])
        #expect(try await change("delete_entry") == ["delete a note", "\(date("2026-12-10")): Old note"])
        #expect(try await change("save_grocery_list") == ["save a grocery list", "Week of \(date("2026-12-14"))", "- Oats", "- Milk"])
        let long = try await change("save_grocery_list", ["items_md": .string((1...30).map { "- Item \($0)" }.joined(separator: "\n"))])
        #expect(long.last == "and 27 more")
        #expect(long.count == 6)
    }

    @Test("Text from an AI app can't fill the question", arguments: [String(repeating: "word ", count: 200), "one\ntwo\r\nthree"])
    func hostileText(text: String) async throws {
        let harness = try await harness()
        let lines = lines(try await harness.tools.access(to: "add_note", arguments: ["text": .string(text)]))
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.count <= VaultTools.shownCharacters && !$0.contains(where: \.isNewline) })
    }

    @Test("Wrong arguments are an error before anything is asked", arguments: [
        ("read_activity", ["id": 99]),
        ("read_activity", [:]),
        ("delete_entry", ["table": "weight", "id": 1]),
        ("delete_entry", ["table": "note", "id": 99]),
        ("read_sleep", ["from": "2026-12-10", "to": "2026-12-01"]),
        ("run_sql", ["sql": "DELETE FROM weight"]),
        ("run_sql", ["sql": "SELECT * FROM missing"]),
        ("read_heart_rate", ["during_day": true, "from": "2026-12-01"]),
        ("read_sleep", ["stages": true, "from": "2026-11-01"]),
        ("read_days", [:]),
        ("read_days", ["data": ["notes"]]),
        ("read_days", ["data": ["sleep"], "by": "month"]),
        ("request_access", ["data": ["sleep"]]),
        ("request_access", ["data": [["kind": "everything"]]]),
        ("request_access", ["data": [["kind": "activity_details"]]]),
        ("request_access", ["data": []]),
        ("request_access", ["data": [["kind": "sleep"], ["from": "today"]]]),
    ] as [(String, [String: Value])])
    func wrongArguments(tool: String, arguments: [String: Value]) async throws {
        let harness = try await harness()
        await #expect(throws: (any Error).self) {
            _ = try await harness.tools.access(to: tool, arguments: arguments)
        }
    }

    @Test("SQL asks for the data behind it", arguments: [
        ("SELECT 1", []),
        ("SELECT name FROM sqlite_master", []),
        ("SELECT * FROM pragma_table_info('sleep')", []),
        ("SELECT dataset FROM sync_state", []),
        ("SELECT COUNT(*) FROM sleep", [.sleep]),
        ("SELECT * FROM v_weight_daily", [.weight]),
        ("SELECT date FROM weight WHERE date IN (SELECT date FROM sleep)", [.sleep, .weight]),
        ("SELECT (SELECT MAX(kcal) FROM meal_log)", [.food]),
        ("WITH RECURSIVE days(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM days WHERE n < 5) SELECT n, (SELECT steps FROM daily_summary LIMIT 1) FROM days", [.steps]),
        ("WITH nights AS (SELECT * FROM sleep) SELECT * FROM nights", [.sleep]),
        ("SELECT date FROM hrv UNION SELECT date FROM activity", [.heartRate, .activities]),
        ("SELECT value FROM json_each('[1,2]')", []),
        ("SELECT * FROM raw_payload JOIN sleep", [.everything]),
        ("SELECT * FROM v_week", [.sleep, .heartRate, .steps, .weight, .activities, .strengthSets, .food]),
        ("SELECT * FROM exercise_set JOIN activity", [.activities, .strengthSets]),
        ("SELECT * FROM activity_file", [.activityDetails]),
        ("SELECT date, stress_avg, steps FROM daily_summary", [.stress, .steps]),
        ("SELECT date FROM daily_summary WHERE resting_hr > 60", [.heartRate]),
        ("SELECT hydration_ml FROM daily_summary", [.food]),
        ("SELECT COUNT(*) FROM daily_summary", [.heartRate, .stress, .steps, .food]),
        ("SELECT date FROM daily_summary", [.heartRate, .stress, .steps, .food]),
        ("SELECT text FROM note", [.notes]),
        ("SELECT * FROM meal_plan JOIN grocery_list", [.mealPlan]),
        ("SELECT value FROM vo2max", [.profile]),

    ] as [(String, [DataKind])])
    func queryKinds(sql: String, expected: [DataKind]) async throws {
        let harness = try Harness()
        let kinds = try await harness.database.writer.read { QueryTables.kinds(of: try $0.makeStatement(sql: sql)) }
        #expect(kinds == expected)
    }

    @Test("Unknown tables count as everything")
    func unknownTables() async throws {
        let harness = try Harness()
        try await harness.database.writer.write { try $0.execute(sql: "CREATE TABLE added_later (x); CREATE TABLE \"odd name(\" (x)") }
        for sql in ["SELECT * FROM added_later", "SELECT * FROM \"odd name(\"", "SELECT * FROM sleep, \"odd name(\""] {
            let kinds = try await harness.database.writer.read { QueryTables.kinds(of: try $0.makeStatement(sql: sql)) }
            #expect(kinds == [.everything], "\(sql)")
        }
    }

    @Test("Weekly check-in asks once for all it reads", arguments: ["", "2026-12-14", "2026-11-02", "2024-01-01", "2027-05-03"])
    func weeklyCheckin(week: String) async throws {
        let harness = try await harness()
        let today = harness.tools.today
        let start = try Prompts.weekStart(week, today: today)
        let checkin = Prompts.checkin(start: start, today: today)
        let asked = try #require(try await harness.tools.access(to: "request_access", arguments: checkin.access))
        var book = ApprovalBook()
        let now = Date()
        book.record(.allow, for: asked, client: "a", name: "A", now: now)
        let text = Prompts.weeklyCheckin(start: start, today: today)
        #expect(text.contains(Output.json(.object(checkin.access))))
        for call in checkin.plans + checkin.readings {
            let request = try #require(try await harness.tools.access(to: call.tool, arguments: call.arguments))
            #expect(book.standing(of: request, client: "a", now: now) == .allowed, "\(call.text)")
            #expect(await !harness.tools.answer(call.tool, arguments: call.arguments).isError, "\(call.text)")
            #expect(text.contains(call.text))
        }
        for tool in ToolCatalog.writeTools.map(\.name) where !["log_meal", "log_strength", "delete_entry"].contains(tool) {
            #expect(text.contains(tool), "\(tool)")
        }
    }

    @Test("The default check-in shows round periods")
    func checkinPeriods() async throws {
        let harness = try await harness()
        let checkin = Prompts.checkin(start: day("2026-12-07"), today: day("2026-12-16"))
        let asked = try await harness.tools.access(to: "request_access", arguments: checkin.access)
        #expect(lines(asked) == [
            "Sleep | the last 59 nights",
            "Heart rate and HRV | the last 59 days",
            "Stress and Body Battery | the last 59 days",
            "Weight and body composition | the last 87 days",
            "Activity list | the last 59 days",
            "Strength sets | the last 59 days",
            "Food and water | the last 59 days",
            "Goals",
            "Training plan | 7 Dec to 27 Dec",
            "Meal plan and grocery lists | 7 Dec to 27 Dec",
            "Notes | the last 31 days",
        ])
    }
}
