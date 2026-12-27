import FitVaultCore
import Foundation
import GarminFIT
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

struct FITToolHarness {
    let directory: URL
    let tools: VaultTools

    init(activities: Bool = true, settings: Settings = Settings()) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-fit-tool-\(UUID().uuidString)", isDirectory: true)
        let folder = directory.appendingPathComponent("activities", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var writer = FITWriter()
        writer.define(local: 0, global: 0, fields: [FITWriter.Field(0, .enumeration), FITWriter.Field(4, .uint32)])
        writer.write(local: 0, [.int(4), .int(1_165_042_800)])
        try FITWriter.zip(name: "5_ACTIVITY.fit", contents: writer.data()).write(to: folder.appendingPathComponent("5.zip"))
        let database = try AppDatabase.inMemory()
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name) VALUES (5, '2026-12-01', '2026-12-01T08:00:00', 'running', 'Morning run')")
            try db.execute(sql: "INSERT INTO activity (id, date, start_local, type_key, name) VALUES (6, '2026-12-02', '2026-12-02T08:00:00', 'running', 'Evening run')")
            try db.execute(sql: "INSERT INTO activity_file (activity_id, path, bytes, sha256, downloaded_at) VALUES (5, '5.zip', 1, 'x', 'x')")
        }
        tools = VaultTools(reader: database.writer, writer: database.writer, activities: activities ? ActivityFiles(folder: folder) : nil, settings: { settings })
    }

    func call(_ arguments: [String: Value]) async -> (text: String, isError: Bool) {
        let result = await tools.call("read_activity", arguments: arguments)
        guard case .text(let text, _, _) = result.content.first else {
            return ("", true)
        }
        return (text, result.isError == true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("read_activity tool")
struct ActivityFITToolTests {
    @Test("Is listed with the read tools")
    func listed() throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        let tool = try #require(harness.tools.tools.first { $0.name == "read_activity" })
        #expect(tool.annotations.readOnlyHint == true)
    }

    @Test("Returns what Garmin stored next to what the watch recorded")
    func decodes() async throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        let result = await harness.call(["id": .int(5), "sections": .array([.string("summary")])])
        #expect(!result.isError)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let activity = try #require(json["activity"] as? [String: Any])
        #expect(activity["id"] as? Int == 5)
        #expect(Set(json.keys) == ["activity", "exercise_sets", "workout_steps", "logged_sets", "recorded"])
        let recorded = try #require(json["recorded"] as? [String: Any])
        let file = try #require(recorded["file"] as? [String: Any])
        #expect(file["checksum_valid"] as? Bool == true)
        #expect(recorded["records"] == nil)
    }

    @Test("The name comes only when GPS sharing is on", arguments: [false, true])
    func name(sharing: Bool) async throws {
        let harness = try FITToolHarness(settings: Settings(shareLocationWithAI: sharing))
        defer { harness.cleanUp() }
        let result = await harness.call(["id": .int(5)])
        #expect(!result.isError)
        #expect(result.text.components(separatedBy: "Morning run").count == (sharing ? 3 : 1))
        #expect(result.text.contains("The activity's name is left out") == !sharing)
    }

    @Test("The time series comes only when it is asked for", arguments: [
        ([:], [.summary, .laps, .sets]),
        (["max_points": 10], [.summary, .laps, .sets, .records]),
        (["from_s": 0], [.summary, .laps, .sets, .records]),
        (["fields": ["heart_rate"]], [.summary, .laps, .sets, .records]),
        (["sections": ["records"]], [.records]),
        (["sections": ["summary"], "max_points": 10], [.summary]),
    ] as [([String: Value], Set<ActivityFITOptions.Section>)])
    func timeSeries(arguments: [String: Value], sections: Set<ActivityFITOptions.Section>) throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        #expect(try harness.tools.fileOptions(Arguments(arguments), Settings()).sections == sections)
    }

    @Test("Explains bad arguments", arguments: [
        (["sections": .string("laps")], "'id' is required."),
        (["id": .int(99)], "No activity with id 99."),
        (["id": .int(5), "sections": .string("laps,gps")], "Unknown section 'gps'."),
        (["id": .int(5), "max_points": .int(-1)], "'max_points' must be 0 or more."),
        (["id": .int(5), "from_s": .int(600), "to_s": .int(60)], "'from_s' must be before 'to_s'."),
    ] as [([String: Value], String)])
    func errors(_ arguments: [String: Value], _ message: String) async throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        let result = await harness.call(arguments)
        #expect(result.isError)
        #expect(result.text.contains(message))
    }

    @Test("Without the file the rest is still there", arguments: [
        (true, 6, "The original file hasn't been downloaded yet."),
        (false, 5, "Activity files are not available"),
    ])
    func missingFile(activities: Bool, id: Int, message: String) async throws {
        let harness = try FITToolHarness(activities: activities)
        defer { harness.cleanUp() }
        let result = await harness.call(["id": .int(id)])
        #expect(!result.isError)
        #expect(result.text.contains(message))
        #expect(result.text.contains("running"))
    }
}
