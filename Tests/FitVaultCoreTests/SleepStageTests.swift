import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Sleep stage timeline")
struct SleepStageTests {
    struct Stored: Equatable {
        let stage: String
        let startGMT: String
        let startLocal: String
        let endLocal: String
        let seconds: Int
    }

    static func database(zone: String? = "Europe/Zurich") throws -> AppDatabase {
        let database = try AppDatabase.inMemory()
        if let zone {
            try database.writer.write { db in
                try db.execute(sql: "INSERT INTO profile (key, value, source, updated_at) VALUES ('time_zone', ?, 'test', '2026-12-14T00:00:00Z')", arguments: [zone])
            }
        }
        return database
    }

    @discardableResult
    static func normalize(_ database: AppDatabase, _ night: String, _ json: JSONValue) async throws -> Int {
        try await database.writer.write { db in
            try Normalize.sleepStages(db, CalendarDate(night)!, json)
        }
    }

    static func stored(_ database: AppDatabase, _ night: String) async throws -> [Stored] {
        try await database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM sleep_stage WHERE date = ? ORDER BY start_gmt", arguments: [night]).map { row in
                Stored(stage: row["stage"], startGMT: row["start_gmt"], startLocal: row["start_local"], endLocal: row["end_local"], seconds: row["duration_s"])
            }
        }
    }

    static func totals(_ rows: [Stored]) -> [String: Int] {
        rows.reduce(into: [:]) { $0[$1.stage, default: 0] += $1.seconds }
    }

    @Test("Each stretch keeps its order, stage and local times, and the stages add up to the night's totals")
    func segments() async throws {
        let database = try Self.database()
        let json = sleepData(CalendarDate("2026-12-16")!, stages: typicalNight)
        let count = try await Self.normalize(database, "2026-12-16", json)
        let rows = try await Self.stored(database, "2026-12-16")

        #expect(count == typicalNight.count)
        #expect(rows.count == typicalNight.count)
        #expect(rows.first == Stored(stage: "light", startGMT: "2026-12-15T23:20:00Z", startLocal: "2026-12-16T00:20:00", endLocal: "2026-12-16T00:31:00", seconds: 660))
        #expect(rows[1].stage == "deep")
        #expect(rows[1].startLocal == "2026-12-16T00:31:00")
        #expect(rows.last?.stage == "rem")
        #expect(rows.last?.endLocal == "2026-12-16T07:13:00")
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.endLocal == $1.startLocal })
        #expect(Self.totals(rows) == [
            "deep": Int(json.number("dailySleepDTO", "deepSleepSeconds") ?? 0),
            "light": Int(json.number("dailySleepDTO", "lightSleepSeconds") ?? 0),
            "rem": Int(json.number("dailySleepDTO", "remSleepSeconds") ?? 0),
            "awake": Int(json.number("dailySleepDTO", "awakeSleepSeconds") ?? 0),
        ])
    }

    @Test("Local times follow the night's own offset, even away from the profile time zone")
    func travel() async throws {
        let database = try Self.database()
        try await Self.normalize(database, "2026-07-04", sleepData(CalendarDate("2026-07-04")!, offsetHours: -4, bedtimeMinutes: -60, stages: [(1, 30), (0, 60)]))
        let rows = try await Self.stored(database, "2026-07-04")
        #expect(rows.first?.startGMT == "2026-07-04T03:00:00Z")
        #expect(rows.first?.startLocal == "2026-07-03T23:00:00")
        #expect(rows.last?.endLocal == "2026-07-04T00:30:00")

        var withoutSummary = sleepData(CalendarDate("2026-12-16")!, stages: [(1, 30)])
        if case .object(var object) = withoutSummary {
            object["dailySleepDTO"] = nil
            withoutSummary = .object(object)
        }
        try await Self.normalize(database, "2026-12-16", withoutSummary)
        #expect(try await Self.stored(database, "2026-12-16").first?.startLocal == "2026-12-16T00:20:00")

        let unknownZone = try Self.database(zone: nil)
        try await Self.normalize(unknownZone, "2026-12-16", withoutSummary)
        #expect(try await Self.stored(unknownZone, "2026-12-16").first?.startLocal == "2026-12-15T23:20:00")
    }

    @Test("Unknown codes are kept as unknown and broken entries are skipped")
    func tolerant() async throws {
        let database = try Self.database()
        let json: JSONValue = [
            "sleepLevels": [
                ["startGMT": "2026-12-15T23:00:00.0", "endGMT": "2026-12-15T23:30:00.0", "activityLevel": 7],
                ["startGMT": "2026-12-15T23:30:00.0", "activityLevel": 1],
                ["startGMT": "2026-12-16T00:00:00.0", "endGMT": "2026-12-15T23:59:00.0", "activityLevel": 1],
                ["startGMT": "2026-12-16T00:00:00.0", "endGMT": "2026-12-16T00:10:00.0", "activityLevel": .number(2), "somethingNew": .bool(true)],
            ],
        ]
        let count = try await Self.normalize(database, "2026-12-16", json)
        let rows = try await Self.stored(database, "2026-12-16")
        #expect(count == 2)
        #expect(rows.map(\.stage) == ["unknown", "rem"])
        #expect(try await Self.normalize(database, "2026-12-16", ["unexpected": "shape"]) == 0)
        #expect(try await Self.stored(database, "2026-12-16").isEmpty)
    }

    @Test("The summary finds first deep and REM sleep, awake periods and the longest unbroken sleep")
    func summary() async throws {
        let database = try Self.database()
        try await Self.normalize(database, "2026-12-16", sleepData(CalendarDate("2026-12-16")!, stages: typicalNight))
        let segments = try await database.writer.read { try SleepTimeline.segments($0, night: "2026-12-16") }
        let summary = SleepTimeline.summary(segments)

        #expect(summary.seconds == [.light: 219 * 60, .deep: 108 * 60, .rem: 71 * 60, .awake: 15 * 60])
        #expect(summary.firstDeepAfterSeconds == 11 * 60)
        #expect(summary.firstREMAfterSeconds == 74 * 60)
        #expect(summary.awakePeriods == 2)
        #expect(summary.longestAwakeSeconds == 14 * 60)
        #expect(summary.deepPeriods == 3)
        #expect(summary.remPeriods == 4)
        #expect(summary.stageChanges == 16)
        #expect(summary.longestSleepSeconds == 246 * 60)

        let split = [
            SleepSegment(stage: .light, startLocal: "a", endLocal: "b", seconds: 60),
            SleepSegment(stage: .light, startLocal: "b", endLocal: "c", seconds: 120),
            SleepSegment(stage: .deep, startLocal: "c", endLocal: "d", seconds: 60),
        ]
        #expect(SleepTimeline.merged(split).map(\.seconds) == [180, 60])
        #expect(SleepTimeline.summary(split).stageChanges == 1)
        #expect(SleepTimeline.summary([]) == SleepTimelineSummary())
    }

    @Test("A night Garmin later returns archived keeps the timeline already stored")
    func keepsEarlierData() async throws {
        let vault = try TestVault()
        let full = MockSource { request in
            .json(sleepData(CalendarDate(request.query["date"] ?? "")!, stages: typicalNight))
        }
        let archived = MockSource { request in
            .json(archivedSleep(CalendarDate(request.query["date"] ?? "")!))
        }
        let options = SyncOptions(backfill: false, datasets: [.sleepStages])
        _ = try await vault.engine(MockSource { _ in .noContent }, webSource: full).run(options)
        #expect(full.recorded.allSatisfy { $0.path == "/sleep-service/sleep/dailySleepData" && $0.query["nonSleepBufferMinutes"] == "60" })
        vault.setToday("2026-12-15")
        _ = try await vault.engine(MockSource { _ in .noContent }, webSource: archived).run(options)

        #expect(archived.recorded.count == 5)
        #expect(try await vault.count("SELECT COUNT(DISTINCT date) FROM sleep_stage") == 4)
        #expect(try await vault.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-12-14'") == typicalNight.count)
        #expect(try await vault.count("SELECT COUNT(*) FROM raw_payload WHERE dataset = 'sleepStages'") == 5)
    }

    @Test("The history download only asks for nights the vault has sleep for")
    func onlyNightsWithSleep() async throws {
        let vault = try TestVault()
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate("2026-11-01")
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
            for night in ["2026-11-05", "2026-11-20", "2026-12-01", "2026-12-13"] {
                try db.execute(sql: "INSERT INTO sleep (date, start_local, duration_s) VALUES (?, ?, 25000)", arguments: [night, night + "T00:20:00"])
            }
        }
        let web = MockSource { request in
            .json(sleepData(CalendarDate(request.query["date"] ?? "")!, stages: typicalNight))
        }
        _ = try await vault.engine(MockSource { _ in .noContent }, webSource: web).run(SyncOptions(datasets: [.sleepStages]))

        let asked = web.recorded.compactMap { $0.query["date"] }
        #expect(asked == ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-01", "2026-11-20", "2026-11-05"])
        let state = try await vault.state(.sleepStages)
        #expect(state.backfillDone)
        #expect(state.oldestSynced == CalendarDate("2026-11-01"))
        #expect(state.dataFloor == CalendarDate("2026-11-05"))
    }
}

@Suite("Archived night restore")
struct SleepRestoreTests {
    static let start = "2026-09-01"
    static let hotFrom = CalendarDate("2026-10-01")!

    static func vault(evening: Set<String> = []) async throws -> TestVault {
        let vault = try TestVault()
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate(start)
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
            for night in (CalendarDate(start)!...CalendarDate("2026-12-14")!).days {
                let bedtime = evening.contains(night.description) ? night.adding(days: -1).description + "T23:10:00" : night.description + "T00:20:00"
                try db.execute(sql: "INSERT INTO sleep (date, start_local, duration_s) VALUES (?, ?, 25000)", arguments: [night.description, bedtime])
            }
        }
        return vault
    }

    static func web(
        restored: Locked<Set<String>>,
        available: @escaping @Sendable (CalendarDate, Set<String>) -> Bool = { night, restored in night >= hotFrom || restored.contains(night.description) }
    ) -> MockSource {
        MockSource(handler: { request in
            let night = CalendarDate(request.query["date"] ?? "")!
            return .json(available(night, restored.current) ? sleepData(night, stages: typicalNight) : archivedSleep(night))
        }, restore: { day in
            restored.withValue { _ = $0.insert(day.description) }
            return .submitted
        })
    }

    static func run(_ vault: TestVault, _ web: MockSource, perDay: Int) async throws -> SyncReport {
        var settings = Settings()
        settings.connectWebRestoresPerDay = perDay
        return try await vault.engine(MockSource { _ in .noContent }, webSource: web, historyStart: start, settings: settings)
            .run(SyncOptions(datasets: [.sleepStages]))
    }

    @Test("Archived nights are restored through the same queue, newest first, and downloaded right after")
    func restoresNights() async throws {
        let vault = try await Self.vault()
        let web = Self.web(restored: Locked([]))
        let report = try await Self.run(vault, web, perDay: 3)

        #expect(report.restore == RestoreSummary(requested: 3, restored: 3))
        #expect(web.restores.current.map(\.description) == ["2026-09-30", "2026-09-29", "2026-09-28"])
        #expect(try await vault.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-09-28'") == typicalNight.count)
        #expect(try await vault.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-09-27'") == 0)
        #expect(try await vault.state(.sleepStages).dataFloor == CalendarDate("2026-09-28"))
        let progress = try await vault.database.writer.read { db in
            try ArchiveRestore.progress(db, start: CalendarDate(Self.start)!, today: CalendarDate("2026-12-14")!, now: vault.clock.current)
        }
        #expect(progress.remaining == 27)
    }

    @Test("A night that starts the evening before also asks for that day, and a restored day re-checks the next night")
    func eveningNights() async throws {
        let evening: @Sendable (CalendarDate, Set<String>) -> Bool = { night, restored in
            night.description != "2026-09-20" || restored.contains("2026-09-19")
        }
        let vault = try await Self.vault(evening: ["2026-09-20"])
        let web = Self.web(restored: Locked([]), available: evening)
        let report = try await Self.run(vault, web, perDay: 5)

        #expect(web.restores.current.map(\.description) == ["2026-09-20", "2026-09-19"])
        #expect(report.restore?.restored == 2)
        #expect(try await vault.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-09-20'") == typicalNight.count)

        let other = try await Self.vault(evening: ["2026-09-20"])
        try await other.database.writer.write { db in
            try db.execute(sql: "INSERT INTO connect_web_restore (date, status, attempts) VALUES ('2026-09-20', 'unavailable', 3)")
        }
        let next = Self.web(restored: Locked([]), available: evening)
        _ = try await Self.run(other, next, perDay: 5)
        #expect(next.restores.current.map(\.description) == ["2026-09-19"])
        #expect(try await other.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-09-20'") == typicalNight.count)
    }

    @Test("Days with their steps already back are still restored for a missing night")
    func stepsAndNights() async throws {
        let vault = try await Self.vault()
        try await vault.database.writer.write { db in
            for day in (CalendarDate(Self.start)!...CalendarDate("2026-12-14")!).days {
                try db.execute(sql: "INSERT INTO daily_summary (date, steps) VALUES (?, 960)", arguments: [day.description])
            }
        }
        let restored = Locked<Set<String>>([])
        let web = MockSource(handler: { request in
            let day = CalendarDate(request.query["date"] ?? "")!
            if request.path.contains("dailySleepData") {
                return .json(day >= Self.hotFrom || restored.current.contains(day.description) ? sleepData(day, stages: typicalNight) : archivedSleep(day))
            }
            return .json(stepsChart(day, total: 960))
        }, restore: { day in
            restored.withValue { _ = $0.insert(day.description) }
            return .submitted
        })
        var settings = Settings()
        settings.connectWebRestoresPerDay = 2
        let report = try await vault.engine(MockSource { _ in .noContent }, webSource: web, historyStart: Self.start, settings: settings)
            .run(SyncOptions(datasets: [.stepsIntraday, .sleepStages]))

        #expect(report.restore == RestoreSummary(requested: 2, restored: 2))
        #expect(web.restores.current.map(\.description) == ["2026-09-30", "2026-09-29"])
        #expect(web.recorded(containing: "dailySummaryChart").count == (CalendarDate(Self.start)!...CalendarDate("2026-12-14")!).dayCount)
        #expect(try await vault.count("SELECT COUNT(*) FROM sleep_stage WHERE date = '2026-09-29'") == typicalNight.count)
    }
}
