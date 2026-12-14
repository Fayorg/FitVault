import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("15-minute steps")
struct StepsIntervalTests {
    struct Bucket: Equatable {
        let startGMT: String
        let endGMT: String
        let startLocal: String
        let endLocal: String
        let steps: Int
    }

    static func database(zone: String? = "Europe/Berlin") throws -> AppDatabase {
        let database = try AppDatabase.inMemory()
        if let zone {
            try database.writer.write { db in
                try db.execute(sql: "INSERT INTO profile (key, value, source, updated_at) VALUES ('time_zone', ?, 'test', '2026-12-14T00:00:00Z')", arguments: [zone])
            }
        }
        return database
    }

    @discardableResult
    static func normalize(_ database: AppDatabase, _ day: String, _ json: JSONValue) async throws -> Int {
        try await database.writer.write { db in
            try Normalize.stepsIntraday(db, CalendarDate(day)!, json)
        }
    }

    static func buckets(_ database: AppDatabase, _ day: String) async throws -> [Bucket] {
        try await database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM steps_interval WHERE date = ? ORDER BY start_gmt", arguments: [day]).map { row in
                Bucket(startGMT: row["start_gmt"], endGMT: row["end_gmt"], startLocal: row["start_local"], endLocal: row["end_local"], steps: row["steps"])
            }
        }
    }

    static func sum(_ buckets: [Bucket]) -> Int {
        buckets.reduce(0) { $0 + $1.steps }
    }

    @Test("A day's buckets add up to its total and carry local times")
    func dayTotals() async throws {
        let database = try Self.database()
        let stored = try await Self.normalize(database, "2026-12-13", stepsChart(CalendarDate("2026-12-13")!, offsetHours: 1, total: 12_345))
        let buckets = try await Self.buckets(database, "2026-12-13")

        #expect(stored == 96)
        #expect(buckets.count == 96)
        #expect(Self.sum(buckets) == 12_345)
        #expect(buckets.first == Bucket(startGMT: "2026-12-12T23:00:00Z", endGMT: "2026-12-12T23:15:00Z", startLocal: "2026-12-13T00:00:00", endLocal: "2026-12-13T00:15:00", steps: 185))
        #expect(buckets.last?.endLocal == "2026-12-14T00:00:00")
        let details = try await database.writer.read { db -> [String] in
            try Row.fetchAll(db, sql: "SELECT activity_level, activity_level_constant, pushes FROM steps_interval ORDER BY start_gmt LIMIT 1").map { row in
                let level: String? = row["activity_level"]
                let constant: Int? = row["activity_level_constant"]
                let pushes: Int? = row["pushes"]
                return "\(level ?? "nil") \(constant.map(String.init) ?? "nil") \(pushes.map(String.init) ?? "nil")"
            }
        }
        #expect(details == ["active 0 0"])
    }

    @Test("Days that share an hour around the spring DST change keep both sets of buckets")
    func springForward() async throws {
        let database = try Self.database()
        try await Self.normalize(database, "2025-03-29", stepsChart(CalendarDate("2025-03-29")!, offsetHours: 1, total: 9_000))
        try await Self.normalize(database, "2025-03-30", stepsChart(CalendarDate("2025-03-30")!, offsetHours: 2, total: 4_800))
        let saturday = try await Self.buckets(database, "2025-03-29")
        let sunday = try await Self.buckets(database, "2025-03-30")

        #expect(saturday.count == 96)
        #expect(sunday.count == 96)
        #expect(Self.sum(saturday) == 9_000)
        #expect(Self.sum(sunday) == 4_800)
        #expect(Set(saturday.map(\.startGMT)).intersection(sunday.map(\.startGMT)).count == 4)
        #expect(saturday.last?.startLocal == "2025-03-29T23:45:00")
        #expect(sunday.first?.startGMT == "2025-03-29T22:00:00Z")
        #expect(sunday.first?.startLocal == "2025-03-29T23:00:00")
        #expect(sunday.first { $0.startGMT == "2025-03-30T00:45:00Z" }?.startLocal == "2025-03-30T01:45:00")
        #expect(sunday.first { $0.startGMT == "2025-03-30T01:00:00Z" }?.startLocal == "2025-03-30T03:00:00")
        #expect(sunday.last?.endLocal == "2025-03-31T00:00:00")
    }

    @Test("The 25-hour autumn DST day keeps the repeated hour")
    func fallBack() async throws {
        let database = try Self.database()
        try await Self.normalize(database, "2025-10-26", stepsChart(CalendarDate("2025-10-26")!, offsetHours: 2, total: 10_000, buckets: 100))
        let buckets = try await Self.buckets(database, "2025-10-26")

        #expect(buckets.count == 100)
        #expect(Self.sum(buckets) == 10_000)
        #expect(buckets.first?.startLocal == "2025-10-26T00:00:00")
        #expect(buckets.filter { $0.startLocal == "2025-10-26T02:00:00" }.map(\.startGMT) == ["2025-10-26T00:00:00Z", "2025-10-26T01:00:00Z"])
        #expect(buckets.last?.endLocal == "2025-10-27T00:00:00")
    }

    @Test("Days recorded in another time zone use that day's own offset")
    func travel() async throws {
        let away = try Self.database()
        try await Self.normalize(away, "2026-07-04", stepsChart(CalendarDate("2026-07-04")!, offsetHours: -4, total: 960))
        let buckets = try await Self.buckets(away, "2026-07-04")
        #expect(buckets.first?.startGMT == "2026-07-04T04:00:00Z")
        #expect(buckets.first?.startLocal == "2026-07-04T00:00:00")
        #expect(buckets.last?.endLocal == "2026-07-05T00:00:00")

        let unknown = try Self.database(zone: nil)
        try await Self.normalize(unknown, "2026-12-13", stepsChart(CalendarDate("2026-12-13")!, offsetHours: 1, total: 960))
        #expect(try await Self.buckets(unknown, "2026-12-13").first?.startLocal == "2026-12-13T00:00:00")
    }

    @Test("Normalizing a day again replaces its buckets, and a day without steps keeps none")
    func replaces() async throws {
        let database = try Self.database()
        let day = CalendarDate("2026-12-14")!
        try await Self.normalize(database, "2026-12-14", stepsChart(day, total: 1_000))
        try await Self.normalize(database, "2026-12-14", stepsChart(day, total: 500, buckets: 60))
        let partial = try await Self.buckets(database, "2026-12-14")
        #expect(partial.count == 60)
        #expect(Self.sum(partial) == 500)

        let placeholder = try await Self.normalize(database, "2026-12-14", stepsChart(day, steps: Array(repeating: 0, count: 95)))
        #expect(placeholder == 0)
        #expect(try await Self.buckets(database, "2026-12-14").isEmpty)
        #expect(try await Self.normalize(database, "2026-12-14", .array([])) == 0)
    }

    @Test("Missing or unexpected fields never stop a sync")
    func tolerant() async throws {
        let database = try Self.database()
        let json: JSONValue = [
            ["startGMT": "2026-12-13T08:00:00.0", "steps": 10, "somethingNew": ["a": 1]],
            ["endGMT": "2026-12-13T08:30:00.0", "steps": 99],
            ["startGMT": "2026-12-13T08:30:00.0", "endGMT": "2026-12-13T08:45:00.0", "primaryActivityLevel": .null],
        ]
        let stored = try await Self.normalize(database, "2026-12-13", json)
        let buckets = try await Self.buckets(database, "2026-12-13")

        #expect(stored == 2)
        #expect(buckets.map(\.steps) == [10, 0])
        #expect(buckets.first?.endGMT == "2026-12-13T08:15:00Z")
        #expect(try await Self.normalize(database, "2026-12-13", ["unexpected": "shape"]) == 0)
    }

    @Test("A day Garmin later returns empty keeps the steps already stored")
    func keepsEarlierData() async throws {
        let vault = try TestVault()
        let full = MockSource { request in
            .json(stepsChart(CalendarDate(request.query["date"] ?? "")!, total: 960))
        }
        let empty = MockSource { request in
            .json(stepsChart(CalendarDate(request.query["date"] ?? "")!, steps: Array(repeating: 0, count: 95)))
        }
        let options = SyncOptions(backfill: false, datasets: [.stepsIntraday])
        _ = try await vault.engine(MockSource { _ in .noContent }, webSource: full).run(options)
        let before = try await vault.database.writer.read { try String.fetchAll($0, sql: "SELECT sha256 FROM raw_payload WHERE dataset = 'stepsIntraday' ORDER BY key") }
        vault.setToday("2026-12-15")
        _ = try await vault.engine(MockSource { _ in .noContent }, webSource: empty).run(options)

        #expect(empty.recorded.count == 5)
        let after = try await vault.database.writer.read { try String.fetchAll($0, sql: "SELECT sha256 FROM raw_payload WHERE dataset = 'stepsIntraday' AND key < '2026-12-15' ORDER BY key") }
        #expect(after == before)
        #expect(try await vault.count("SELECT COUNT(*) FROM raw_payload WHERE dataset = 'stepsIntraday'") == 5)
        #expect(try await vault.count("SELECT COUNT(*) FROM steps_interval") == 4 * 96)
        #expect(try await vault.count("SELECT SUM(steps) FROM steps_interval WHERE date = '2026-12-14'") == 960)
    }
}
