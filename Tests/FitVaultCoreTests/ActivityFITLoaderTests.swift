import Foundation
import GarminFIT
import GRDB
import Testing
@testable import FitVaultCore

struct FITVault {
    let directory: URL
    let activities: URL
    let database: AppDatabase

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fitvault-fit-\(UUID().uuidString)", isDirectory: true)
        activities = directory.appendingPathComponent("activities", isDirectory: true)
        try FileManager.default.createDirectory(at: activities, withIntermediateDirectories: true)
        database = try AppDatabase.inMemory()
    }

    func addActivity(_ id: Int, type: String = "running", start: String = "2026-12-01T07:00:00") async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO activity (id, date, start_local, type_key, name) VALUES (?, ?, ?, ?, ?)",
                arguments: [id, String(start.prefix(10)), start, type, "Activity \(id)"]
            )
        }
    }

    func addFile(_ id: Int, contents: Data?) async throws {
        let name = "\(id).zip"
        if let contents {
            try contents.write(to: activities.appendingPathComponent(name))
        }
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO activity_file (activity_id, path, bytes, sha256, downloaded_at) VALUES (?, ?, ?, 'x', 'x')",
                arguments: [id, name, contents?.count ?? 0]
            )
        }
    }

    func markMissing(_ id: Int) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "INSERT INTO raw_payload (dataset, key, date, fetched_at, changed_at, http_status, sha256, body) VALUES ('activity_file_missing', ?, NULL, 'x', 'x', 404, 'x', x'')",
                arguments: [String(id)]
            )
        }
    }

    func loader(settings: Settings = Settings()) -> ActivityFITLoader {
        ActivityFITLoader(reader: database.writer, activities: ActivityFiles(folder: activities)) { settings }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite("Activity file loading")
struct ActivityFITLoaderTests {
    static func sampleZip() -> Data {
        var writer = FITWriter()
        writer.define(local: 0, global: 0, fields: [FITWriter.Field(0, .enumeration), FITWriter.Field(1, .uint16)])
        writer.write(local: 0, [.int(4), .int(1)])
        return FITWriter.zip(name: "1_ACTIVITY.fit", contents: writer.data())
    }

    @Test("Explains why a file is not available")
    func missingReasons() async throws {
        let vault = try FITVault()
        defer { vault.cleanUp() }
        try await vault.addActivity(1)
        try await vault.addActivity(2)
        try await vault.addActivity(3)
        try await vault.markMissing(2)
        try await vault.addFile(3, contents: nil)
        await #expect(throws: ActivityFITError.unknownActivity(99)) { try await vault.loader().load(id: 99) }
        await #expect(throws: ActivityFITError.notDownloaded(1)) { try await vault.loader().load(id: 1) }
        await #expect(throws: ActivityFITError.downloadsOff(1)) { try await vault.loader(settings: Settings(downloadActivityFiles: false)).load(id: 1) }
        await #expect(throws: ActivityFITError.noOriginalFile(2)) { try await vault.loader().load(id: 2) }
        await #expect(throws: ActivityFITError.missingOnDisk(3)) { try await vault.loader().load(id: 3) }
    }

    @Test("Reports a file that is not a FIT archive")
    func unreadable() async throws {
        let vault = try FITVault()
        defer { vault.cleanUp() }
        try await vault.addActivity(4)
        try await vault.addFile(4, contents: Data("not a fit file at all".utf8))
        do {
            _ = try await vault.loader().load(id: 4)
            Issue.record("Expected an error")
        } catch let error as ActivityFITError {
            guard case .unreadable(4, _) = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(error.description.hasPrefix("The original file could not be read"))
        }
    }

    @Test("Loads a zipped file and lists stored ids")
    func loads() async throws {
        let vault = try FITVault()
        defer { vault.cleanUp() }
        try await vault.addActivity(5)
        try await vault.addFile(5, contents: Self.sampleZip())
        let loaded = try await vault.loader().load(id: 5)
        #expect(loaded.activity.name == "Activity 5")
        #expect(loaded.file.messages.count == 1)
        #expect(loaded.file.checksumValid)
        #expect(try await vault.loader().storedActivityIDs() == [5])
    }
}
