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

    init(activities: Bool = true) throws {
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
        tools = VaultTools(reader: database.writer, writer: database.writer, activities: activities ? ActivityFiles(folder: folder) : nil)
    }

    func call(_ arguments: [String: Value]) async -> (text: String, isError: Bool) {
        let result = await tools.call("activity_fit", arguments: arguments)
        guard case .text(let text, _, _) = result.content.first else {
            return ("", true)
        }
        return (text, result.isError == true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("activity_fit tool")
struct ActivityFITToolTests {
    @Test("Is listed with the read tools")
    func listed() throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        let tool = try #require(harness.tools.tools.first { $0.name == "activity_fit" })
        #expect(tool.annotations.readOnlyHint == true)
    }

    @Test("Decodes a stored file")
    func decodes() async throws {
        let harness = try FITToolHarness()
        defer { harness.cleanUp() }
        let result = await harness.call(["id": .int(5), "sections": .array([.string("summary")])])
        #expect(!result.isError)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        let activity = try #require(json["activity"] as? [String: Any])
        #expect(activity["id"] as? Int == 5)
        #expect(activity["name"] as? String == "Morning run")
        let file = try #require(json["file"] as? [String: Any])
        #expect(file["checksum_valid"] as? Bool == true)
        #expect(json["records"] == nil)
    }

    @Test("Explains bad arguments and missing files", arguments: [
        (["sections": .string("laps")], "'id' is required."),
        (["id": .int(99)], "No activity with id 99."),
        (["id": .int(6)], "The original file hasn't been downloaded yet."),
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

    @Test("Says so when the setup has no activity files")
    func noActivitiesFolder() async throws {
        let harness = try FITToolHarness(activities: false)
        defer { harness.cleanUp() }
        let result = await harness.call(["id": .int(5)])
        #expect(result.isError)
        #expect(result.text.contains("Activity files are not available"))
    }
}
