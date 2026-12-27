import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

struct PrivacyHarness {
    static let summary = #"{"activityId":1,"activityName":"Testville Running","startLatitude":12.3456,"startLongitude":65.4321,"endLatitude":12.3511,"endLongitude":65.4377,"locationName":"Testville","distance":5012.4}"#
    static let details = #"{"activityId":1,"activityName":"Testville Running","locationName":"Testville","summaryDTO":{"startLatitude":12.3456,"startLongitude":65.4321,"distance":5012.4},"splitSummaries":[{"splitType":"INTERVAL","startLatitude":12.3456,"endLongitude":65.4377,"distance":1000.5}]}"#

    let harness: Harness

    init(sharing: Bool) async throws {
        harness = try Harness(settings: Settings(shareLocationWithAI: sharing))
        try await harness.database.writer.write { db in
            for id in 1...2 {
                try db.execute(sql: "INSERT INTO activity (id, date, name) VALUES (?, '2026-12-15', 'Testville Running')", arguments: [id])
            }
            for (dataset, key, body) in [("activities", "1", Self.summary), ("activity_details", "1", Self.details), ("activity_details", "2", #"{"startLatitude":12.3456"#)] {
                try db.execute(
                    sql: "INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body) VALUES (?, ?, NULL, 'x', 'x', 200, 'x', ?)",
                    arguments: [dataset, key, Data(body.utf8)]
                )
            }
        }
    }

    func sql(_ query: String) async -> ToolAnswer {
        await harness.tools.answer("run_sql", arguments: ["sql": .string(query)])
    }
}

@Suite("Location privacy")
struct LocationPrivacyTests {
    @Test("With sharing off, a query never gets coordinates or places, however deep they sit", arguments: [
        "SELECT * FROM raw_activities",
        "SELECT * FROM raw_activity_details",
        "SELECT value FROM raw_activity_details, json_tree(body) WHERE json_valid(body)",
        "SELECT json_extract(body, '$.summaryDTO.startLatitude') AS a, json_extract(body, '$.splitSummaries[0].endLongitude') AS b FROM raw_activity_details",
        "SELECT hex(body) FROM raw_activity_details",
        "SELECT name, id FROM activity",
        "SELECT id AS place FROM activity WHERE name IS NOT NULL",
    ])
    func hidesPlaces(query: String) async throws {
        let answer = try await PrivacyHarness(sharing: false).sql(query)
        #expect(!answer.isError, "\(answer.text)")
        for hidden in ["atitude", "ongitude", "12.3", "65.4", "31322E33", "Testville", "5465737476696C6C65", #"[[1]"#] {
            #expect(!answer.text.contains(hidden), "\(hidden)")
        }
    }

    @Test("With sharing off, everything else stays")
    func keepsTheRest() async throws {
        let harness = try await PrivacyHarness(sharing: false)
        let details = await harness.sql("SELECT body FROM raw_activity_details")
        for kept in ["activityId", "5012.4", "INTERVAL", "1000.5"] {
            #expect(details.text.contains(kept), "\(kept)")
        }
        #expect(await harness.sql("SELECT COUNT(*) - COUNT(body) AS unreadable FROM raw_activity_details").text.contains("[[1]]"))
    }

    @Test("With sharing on, a query gets the name and Garmin's answer unchanged")
    func sharesPlaces() async throws {
        let answer = try await PrivacyHarness(sharing: true).harness.call("run_sql", ["sql": "SELECT body, name FROM raw_activity_details JOIN activity ON id = activity_id WHERE id = 1"])
        #expect(rows(answer.json).first?["body"] as? String == PrivacyHarness.details)
        #expect(rows(answer.json).first?["name"] as? String == "Testville Running")
    }

    @Test("No table has a coordinate column")
    func schemaHasNoCoordinates() throws {
        for table in QueryTables.all {
            #expect(table.columnNames.filter { LocationPrivacy.namesPlace($0) || $0.contains("position") } == [], "\(table.name)")
        }
    }

    @Test("A town in the name of an activity reaches an app only when sharing is on", arguments: [false, true])
    func town(sharing: Bool) async throws {
        let harness = try Harness(settings: Settings(shareLocationWithAI: sharing))
        let body = #"{"events":[{"activityName":"Testville Running","type":"running"}],"parentName":"Testville","locationName":"Testville","jetLagTripName":"Testville"}"#
        try await harness.database.writer.write { db in
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name) VALUES (1, '2026-12-15', '2026-12-15T18:00:00', 'running', 'Testville Running')")
            for dataset in Dataset.allCases.map(\.rawValue) + ["activity_details", "activity_workouts"] {
                let isActivity = dataset == "activities" || dataset.hasPrefix("activity_")
                try QueryCopyTests.insert(db, dataset, key: isActivity ? "1" : "2026-12-15", date: isActivity ? nil : CalendarDate("2026-12-15"), body: dataset == "wellnessActivities" ? #"[{"calendarDate":"2026-12-15","activityName":"Testville"}]"# : body)
            }
        }
        for tool in ["list_activities", "read_activity", "read_strength"] {
            let answer = await harness.tools.answer(tool, arguments: tool == "read_activity" ? ["id": 1] : [:])
            #expect(!answer.isError)
            #expect(answer.text.contains("Testville") == (sharing && tool != "read_strength"), "\(tool)")
        }
        for table in QueryTables.all {
            let answer = await harness.tools.answer("run_sql", arguments: ["sql": .string("SELECT * FROM \(table.name)")])
            #expect(!answer.isError)
            #expect(answer.text.contains("Testville") == (sharing && (table.name == "activity" || table.name.hasPrefix("raw_"))), "\(table.name)")
        }
        let days = await harness.tools.answer("read_days", arguments: ["data": .array(VaultTools.comparable.map { .string($0.rawValue) })])
        #expect(!days.isError)
        #expect(!days.text.contains("Testville"))
    }
}
