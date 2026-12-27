import FitVaultCore
import Foundation
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

struct PrivacyHarness {
    static let summary = #"{"activityId":1,"startLatitude":12.3456,"startLongitude":65.4321,"endLatitude":12.3511,"endLongitude":65.4377,"locationName":"Testville","distance":5012.4}"#
    static let details = #"{"activityId":1,"locationName":"Testville","summaryDTO":{"startLatitude":12.3456,"startLongitude":65.4321,"distance":5012.4},"splitSummaries":[{"splitType":"INTERVAL","startLatitude":12.3456,"endLongitude":65.4377,"distance":1000.5}]}"#

    let harness: Harness

    init(sharing: Bool) async throws {
        harness = try Harness(settings: Settings(shareLocationWithAI: sharing))
        try await harness.database.writer.write { db in
            for id in 1...2 {
                try db.execute(sql: "INSERT INTO activity (id, date, name) VALUES (?, '2026-12-15', 'Run')", arguments: [id])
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
    @Test("With sharing off, a query never gets coordinates, however deep they sit", arguments: [
        "SELECT * FROM raw_activities",
        "SELECT * FROM raw_activity_details",
        "SELECT value FROM raw_activity_details, json_tree(body) WHERE json_valid(body)",
        "SELECT json_extract(body, '$.summaryDTO.startLatitude') AS a, json_extract(body, '$.splitSummaries[0].endLongitude') AS b FROM raw_activity_details",
        "SELECT hex(body) FROM raw_activity_details",
    ])
    func hidesCoordinates(query: String) async throws {
        let answer = try await PrivacyHarness(sharing: false).sql(query)
        #expect(!answer.isError, "\(answer.text)")
        for hidden in ["atitude", "ongitude", "12.3", "65.4", "31322E33"] {
            #expect(!answer.text.contains(hidden), "\(hidden)")
        }
    }

    @Test("With sharing off, everything else stays")
    func keepsTheRest() async throws {
        let harness = try await PrivacyHarness(sharing: false)
        let details = await harness.sql("SELECT body FROM raw_activity_details")
        for kept in ["Testville", "5012.4", "INTERVAL", "1000.5"] {
            #expect(details.text.contains(kept), "\(kept)")
        }
        #expect(await harness.sql("SELECT COUNT(*) - COUNT(body) AS unreadable FROM raw_activity_details").text.contains("[[1]]"))
    }

    @Test("With sharing on, a query gets Garmin's answer unchanged")
    func sharesCoordinates() async throws {
        let answer = try await PrivacyHarness(sharing: true).harness.call("run_sql", ["sql": "SELECT body FROM raw_activity_details WHERE activity_id = 1"])
        #expect(rows(answer.json).first?["body"] as? String == PrivacyHarness.details)
    }

    @Test("No table has a coordinate column")
    func schemaHasNoCoordinates() throws {
        for table in QueryTables.all {
            #expect(table.columnNames.filter { LocationPrivacy.isCoordinate($0) || $0.contains("position") } == [], "\(table.name)")
        }
    }
}
