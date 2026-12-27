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
        "daily_metrics": [:],
        "weekly_summary": [:],
        "weight_trend": [:],
        "list_activities": [:],
        "activity_detail": ["id": 1],
        "activity_fit": ["id": 1],
        "sleep": [:],
        "sleep_stages": ["date": "today"],
        "recovery": [:],
        "training_plan": [:],
        "nutrition_log": [:],
        "strength_log": [:],
        "coaching_context": [:],
        "weekly_checkin": [:],
        "describe_schema": [:],
        "run_sql": ["sql": "SELECT * FROM weight"],
    ]

    static let changes: [String: [String: Value]] = [
        "log_meal": ["description": "Oats", "kcal": 650, "protein_g": 45.5, "fiber_g": 6, "meal": "breakfast"],
        "log_strength": ["exercise": "Bench press", "sets": [["reps": 5, "weight_kg": 80], ["reps": 5, "weight_kg": 82.5]]],
        "set_goal": ["kind": "bodyweight", "target": "75 kg", "target_date": "2027-03-01"],
        "plan_training": ["sessions": [["date": "tomorrow", "title": "Easy run"]]],
        "update_training": ["id": 1, "status": "done"],
        "plan_meals": ["meals": [["date": "today", "title": "Pasta"]], "replace_existing": true],
        "save_grocery_list": ["items_md": "- Oats\n- Milk"],
        "add_note": ["text": "Slept badly"],
        "delete_entry": ["table": "note", "id": 1],
    ]

    static let partOfTheAnswer: [String: [DataKind]] = [
        "activity_detail": [.strength],
        "strength_log": [.activities],
    ]

    func harness() async throws -> Harness {
        let harness = try Harness()
        try await harness.seed()
        try await harness.database.writer.write { db in
            try db.execute(sql: "INSERT INTO training_plan (id, date, title, created_at, updated_at) VALUES (1, '2026-12-17', 'Long run', '', '')")
            try db.execute(sql: "INSERT INTO note (id, date, text, created_at) VALUES (1, '2026-12-10', 'Old note', '')")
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
            #expect((request == nil) == ["vault_overview", "describe_schema", "weekly_checkin"].contains(name), "\(name)")
        }
        for (name, arguments) in Self.changes {
            let request = try await harness.tools.access(to: name, arguments: arguments)
            #expect(request?.isChange == true, "\(name)")
        }
        await #expect(throws: ToolError.self) {
            _ = try await harness.tools.access(to: "new_tool", arguments: [:])
        }
    }

    @Test("A read tool never touches a kind of data it didn't ask for")
    func tablesMatchTheQuestion() async throws {
        let harness = try await harness()
        let statements = TracedStatements()
        try await harness.database.writer.write { db in
            db.trace { event in
                if case .statement(let statement) = event {
                    statements.add(statement.sql)
                }
            }
        }
        for (name, arguments) in Self.reads where !["vault_overview", "activity_fit"].contains(name) {
            let request = try await harness.tools.access(to: name, arguments: arguments)
            _ = statements.take()
            let answer = await harness.tools.answer(name, arguments: arguments)
            #expect(!answer.isError, "\(name): \(answer.text)")
            let used = try await harness.database.writer.read { [sql = statements.take()] db in
                try sql.filter { $0.uppercased().hasPrefix("SELECT") || $0.uppercased().hasPrefix("WITH") }
                    .flatMap { QueryTables.kinds(of: try db.makeStatement(sql: $0)) }
            }
            var asked: [DataKind] = []
            if case .read(let needs, _, _, _) = request {
                asked = needs.map(\.kind)
            }
            asked += harness.tools.extras(of: name, arguments: arguments).map(\.need.kind)
            asked += Self.partOfTheAnswer[name] ?? []
            #expect(Set(used).subtracting(asked).isEmpty, "\(name) reads \(Set(used)) but asks for \(asked)")
        }
    }

    @Test("What is left out of an answer exists under that name")
    func extraKeys() async throws {
        let harness = try await harness()
        for (name, arguments) in Self.reads.merging(Self.changes, uniquingKeysWith: { $1 }) {
            let extras = harness.tools.extras(of: name, arguments: arguments)
            guard !extras.isEmpty else {
                continue
            }
            let whole = try #require(try await harness.call(name, arguments).json as? [String: Any])
            let keys = extras.flatMap(\.keys)
            #expect(Set(keys).subtracting(whole.keys).isEmpty, "\(name) has \(whole.keys.sorted())")
            let partial = await harness.tools.answer(name, arguments: arguments, withholding: keys)
            let shared = try #require(try JSONSerialization.jsonObject(with: Data(partial.text.utf8)) as? [String: Any])
            #expect(Set(shared.keys).isDisjoint(with: keys), "\(name)")
            #expect(shared["not_shared"] != nil, "\(name)")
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
        ("sleep", ["from": "today"], "see your sleep from last night"),
        ("sleep", ["from": "yesterday", "to": "yesterday"], "see your sleep from yesterday"),
        ("sleep", [:], "see your sleep from the last 30 nights"),
        ("sleep_stages", ["date": "2026-12-01"], "see your sleep from 1 Dec"),
        ("weight_trend", ["from": "2025-12-01", "to": "2026-01-31"], "see your weight from 1 Dec 2025 to 31 Jan"),
        ("activity_detail", ["id": 1], "see “Upper” from yesterday"),
        ("training_plan", [:], "see your goals, plans and notes"),
        ("nutrition_log", ["from": "today"], "see your food from today"),
        ("run_sql", ["sql": "SELECT kcal FROM nutrition_daily"], "see your food from any date"),
        ("run_sql", ["sql": "SELECT * FROM raw_payload"], "see everything in your vault from any date"),
        ("request_access", ["data": ["sleep"], "from": "today"], "see your sleep from last night"),
    ] as [(String, [String: Value], String)])
    func headlines(tool: String, arguments: [String: Value], expected: String) async throws {
        let harness = try await harness()
        #expect(headline(try await harness.tools.access(to: tool, arguments: arguments)) == expected)
    }

    @Test("Several kinds of data become a list")
    func severalKinds() async throws {
        let harness = try await harness()
        let recovery = try await harness.tools.access(to: "recovery", arguments: ["from": "2026-12-10"])
        #expect(headline(recovery) == "see some of your data")
        #expect(lines(recovery) == ["Sleep | the last 7 nights", "Steps, heart rate and stress | the last 7 days"])
        let context = try await harness.tools.access(to: "coaching_context", arguments: [:])
        #expect(lines(context) == ["Goals, plans and notes", "Weight | latest", "Profile"])
        #expect(harness.tools.access(toResource: "fitvault://profile") == context.map { request in
            guard case .read(let needs, _, _, _) = request else { return request }
            return .read(needs)
        })
        #expect(harness.tools.access(toResource: "fitvault://schema") == nil)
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
        #expect(try await change("plan_meals") == ["plan a meal", "Deletes the meals already planned on these days", "today: Pasta"])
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
        ("activity_detail", ["id": 99]),
        ("activity_fit", [:]),
        ("delete_entry", ["table": "weight", "id": 1]),
        ("delete_entry", ["table": "note", "id": 99]),
        ("sleep", ["from": "2026-12-10", "to": "2026-12-01"]),
        ("run_sql", ["sql": "DELETE FROM weight"]),
        ("run_sql", ["sql": "SELECT * FROM missing"]),
        ("request_access", ["data": ["everything"]]),
        ("request_access", ["data": []]),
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
        ("WITH RECURSIVE days(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM days WHERE n < 5) SELECT n, (SELECT steps FROM daily_summary LIMIT 1) FROM days", [.health]),
        ("WITH nights AS (SELECT * FROM sleep) SELECT * FROM nights", [.sleep]),
        ("SELECT date FROM hrv UNION SELECT date FROM activity", [.health, .activities]),
        ("SELECT value FROM json_each('[1,2]')", []),
        ("SELECT * FROM raw_payload JOIN sleep", [.everything]),
        ("SELECT * FROM v_week", [.sleep, .health, .weight, .activities, .strength, .food]),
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

    @Test("Weekly check-in asks once for all it reads")
    func weeklyCheckin() async throws {
        let harness = try await harness()
        let start = try Prompts.weekStart(nil, today: harness.tools.today)
        let asked = try await harness.tools.access(to: "request_access", arguments: [
            "data": .array(ToolCatalog.requestable.map { .string($0) }),
            "from": .string(start.adding(days: -84).description),
            "to": "today",
        ])
        var book = ApprovalBook()
        let now = Date()
        book.record(.allow, for: try #require(asked), client: "a", name: "A", now: now)
        let end = start.adding(days: 6).description
        let calls: [(String, [String: Value])] = [
            ("coaching_context", [:]),
            ("weight_trend", ["from": .string(start.adding(days: -78).description), "to": .string(end)]),
            ("weekly_summary", ["weeks": 8, "to": .string(end)]),
            ("daily_metrics", ["to": .string(end)]),
            ("recovery", ["to": .string(end)]),
            ("list_activities", ["from": .string(start.adding(days: -7).description), "to": .string(end)]),
            ("strength_log", ["from": .string(start.adding(days: -7).description), "to": .string(end)]),
            ("nutrition_log", ["to": .string(end)]),
            ("training_plan", [:]),
        ]
        for (name, arguments) in calls {
            let request = try #require(try await harness.tools.access(to: name, arguments: arguments))
            #expect(book.standing(of: request, client: "a", now: now) == .allowed, "\(name)")
        }
    }
}
