import FitVaultCore
import Foundation
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

struct PrivacyHarness {
    static let activityBody = #"{"activityId":1,"startLatitude":12.3456,"startLongitude":65.4321,"endLatitude":12.3511,"endLongitude":65.4377,"locationName":"Testville","summaryDTO":{"startLatitude":12.3456,"startLongitude":65.4321,"endLatitude":12.3511,"endLongitude":65.4377,"distance":5012.4}}"#
    static let sleepBody = #"{"calendarDate":"2026-12-01","sleepTimeSeconds":27000}"#

    let directory: URL
    let tools: VaultTools

    init(sharing: Bool) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-privacy-\(UUID().uuidString)", isDirectory: true)
        let url = directory.appendingPathComponent("fitvault.sqlite")
        let database = try AppDatabase.open(at: url)
        try database.writer.write { db in
            for (dataset, key, body) in [("activities", "1", Self.activityBody), ("activity_details", "1", Self.activityBody), ("sleep", "2026-12-01", Self.sleepBody)] {
                try db.execute(
                    sql: "INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body) VALUES (?, ?, NULL, 'x', 'x', 200, 'x', ?)",
                    arguments: [dataset, key, Data(body.utf8)]
                )
            }
        }
        let flag = LocationSharing()
        let reader = try AppDatabase.openReadOnly(at: url) { db in
            try LocationPrivacy.install(db, sharing: flag)
        }
        tools = VaultTools(reader: reader, writer: database.writer, locationSharing: flag, settings: { Settings(shareLocationWithAI: sharing) })
    }

    func sql(_ query: String) async -> (text: String, isError: Bool) {
        let result = await tools.call("run_sql", arguments: ["sql": .string(query)])
        guard case .text(let text, _, _) = result.content.first else {
            return ("", true)
        }
        return (text, result.isError == true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("Location privacy")
struct LocationPrivacyTests {
    @Test("With sharing off, run_sql never returns activity coordinates")
    func hidesCoordinates() async throws {
        let harness = try PrivacyHarness(sharing: false)
        defer { harness.cleanUp() }
        let all = await harness.sql("SELECT dataset, CAST(body AS TEXT) AS body FROM raw_payload")
        #expect(!all.isError)
        #expect(!all.text.contains("Latitude"))
        #expect(!all.text.contains("Longitude"))
        #expect(!all.text.contains("12.3"))
        #expect(all.text.contains("Testville"))
        #expect(all.text.contains("5012.4"))
        #expect(all.text.contains("sleepTimeSeconds"))
        let extracted = await harness.sql("SELECT json_extract(CAST(body AS TEXT), '$.summaryDTO.startLatitude') AS lat, json_extract(CAST(body AS TEXT), '$.startLongitude') AS lon FROM raw_payload WHERE dataset = 'activities'")
        #expect(!extracted.isError)
        #expect(!extracted.text.contains("12.3"))
        #expect(!extracted.text.contains("65.4"))
    }

    @Test("With sharing off, run_sql refuses to bypass the filtered view", arguments: [
        "SELECT body FROM main.raw_payload",
        "SELECT body FROM \"main\".raw_payload",
        "SELECT body FROM MAIN . raw_payload",
        "SELECT body FROM [main].raw_payload",
        "SELECT data FROM sqlite_dbpage",
    ])
    func refusesBypass(_ query: String) async throws {
        let harness = try PrivacyHarness(sharing: false)
        defer { harness.cleanUp() }
        let result = await harness.sql(query)
        #expect(result.isError)
        #expect(result.text.contains("Sharing GPS locations with AI apps is off"))
    }

    @Test("With sharing on, run_sql returns the raw JSON unchanged")
    func sharesCoordinates() async throws {
        let harness = try PrivacyHarness(sharing: true)
        defer { harness.cleanUp() }
        let all = await harness.sql("SELECT CAST(body AS TEXT) AS body FROM raw_payload WHERE dataset = 'activity_details'")
        #expect(all.text.contains("startLatitude"))
        let direct = await harness.sql("SELECT CAST(body AS TEXT) AS body FROM main.raw_payload WHERE dataset = 'activities'")
        #expect(!direct.isError)
        #expect(direct.text.contains("12.3456"))
    }

    @Test("Normalized tables have no coordinate columns")
    func schemaHasNoCoordinates() async throws {
        let harness = try PrivacyHarness(sharing: false)
        defer { harness.cleanUp() }
        let result = await harness.tools.call("describe_schema", arguments: [:])
        guard case .text(let text, _, _) = result.content.first else {
            Issue.record("No text content")
            return
        }
        for word in ["latitude", "longitude", "position_lat", "position_long"] {
            #expect(!text.lowercased().contains(word), "\(word)")
        }
    }
}
