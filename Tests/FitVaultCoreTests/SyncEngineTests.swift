import Foundation
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Sync engine")
struct SyncEngineTests {
    @Test("Range backfill walks back until two empty chunks and records the data floor")
    func rangeBackfillStopsAtDataFloor() async throws {
        let vault = try TestVault()
        let floor = CalendarDate("2024-03-04")!
        let source = MockSource { request in
            guard request.path.hasSuffix("/v2/dailysummaries"), let range = request.queryRange else {
                throw GarminAPIError.http(status: 404, body: nil)
            }
            let items = range.days.map { dailySummaryItem($0, meaningful: $0 >= floor) }
            return .json(["data": .array(items)])
        }
        let report = try await vault.engine(source).run(SyncOptions(datasets: [.dailySummaries]))

        #expect(report.succeeded)
        #expect(report.mode == .backfill)
        let state = try await vault.state(.dailySummaries)
        #expect(state.backfillDone)
        #expect(state.dataFloor == floor)
        #expect(state.newestSynced == CalendarDate("2026-12-14"))
        #expect(source.recorded.count == 6)
        #expect(source.recorded.allSatisfy { ($0.queryRange?.dayCount ?? 0) <= 366 })
        let withSteps = try await vault.count("SELECT COUNT(*) FROM daily_summary WHERE steps IS NOT NULL")
        #expect(withSteps == (floor...CalendarDate("2026-12-14")!).dayCount)
        let raw = try await vault.count("SELECT COUNT(*) FROM raw_payload WHERE dataset = 'dailySummaries' AND date = '2025-01-01'")
        #expect(raw == 1)
    }

    @Test("A 400 on a range halves the chunk size and keeps every day")
    func badRequestHalvesChunk() async throws {
        let vault = try TestVault()
        let source = MockSource { request in
            guard let range = request.pathRange else {
                throw GarminAPIError.http(status: 404, body: nil)
            }
            guard range.dayCount <= 10 else {
                throw GarminAPIError.http(status: 400, body: "{}")
            }
            return .json(.array(range.days.map { ["calendarDate": .string($0.description), "totalSteps": 1234] }))
        }
        let report = try await vault.engine(source, historyStart: "2026-11-01").run(SyncOptions(datasets: [.steps]))

        #expect(report.succeeded)
        let state = try await vault.state(.steps)
        #expect(state.chunkDays == 7)
        #expect(state.backfillDone)
        #expect(state.oldestSynced == CalendarDate("2026-11-01"))
        let stored = try await vault.count("SELECT COUNT(DISTINCT date) FROM raw_payload WHERE dataset = 'steps'")
        #expect(stored == (CalendarDate("2026-11-01")!...CalendarDate("2026-12-14")!).dayCount)
    }

    @Test("One failing dataset does not stop the others")
    func errorsAreIsolated() async throws {
        let vault = try TestVault()
        let source = MockSource { request in
            if request.path.contains("/sleep-service/") {
                throw GarminAPIError.http(status: 500, body: "boom")
            }
            return .json(["hrvSummaries": []])
        }
        let report = try await vault.engine(source, historyStart: "2026-12-01").run(SyncOptions(backfill: false, datasets: [.sleep, .hrv]))

        #expect(report.aborted == nil)
        #expect(report.failures.keys.sorted { $0.rawValue < $1.rawValue } == [.sleep])
        let sleep = try await vault.state(.sleep)
        let hrv = try await vault.state(.hrv)
        #expect(sleep.lastError != nil)
        #expect(sleep.lastSuccessAt == nil)
        #expect(hrv.lastSuccessAt != nil)
        #expect(hrv.lastError == nil)
        let runs = try await vault.count("SELECT COUNT(*) FROM sync_run WHERE outcome = 'partial'")
        #expect(runs == 1)
    }

    @Test("Authentication errors abort the whole sync")
    func authErrorsAbort() async throws {
        let vault = try TestVault()
        let source = MockSource { _ in
            throw GarminAPIError.unauthorized
        }
        let report = try await vault.engine(source).run(SyncOptions(datasets: [.dailySummaries, .sleep]))

        #expect(report.aborted != nil)
        #expect(source.recorded.count == 1)
        #expect(source.recorded(containing: "/sleep-service/").isEmpty)
    }

    @Test("Incremental syncs re-fetch a three day overlap")
    func incrementalOverlap() async throws {
        let vault = try TestVault()
        let source = MockSource { request in
            let range = request.pathRange!
            return .json(.array(range.days.map { ["calendarDate": .string($0.description), "totalSteps": 1] }))
        }
        _ = try await vault.engine(source).run(SyncOptions(backfill: false, datasets: [.steps]))
        vault.setToday("2026-12-16")
        _ = try await vault.engine(source).run(SyncOptions(backfill: false, datasets: [.steps]))

        let ranges = source.recorded.compactMap(\.pathRange)
        #expect(ranges == [CalendarDate("2026-12-11")!...CalendarDate("2026-12-14")!, CalendarDate("2026-12-11")!...CalendarDate("2026-12-16")!])
        let state = try await vault.state(.steps)
        #expect(!state.backfillDone)
    }

    @Test("Per-day datasets stop at the daily summary data floor")
    func perDayRespectsFloor() async throws {
        let vault = try TestVault()
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate("2026-12-01")
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
        }
        let source = MockSource { request in
            .json(["calendarDate": .string(request.query["date"] ?? ""), "restingHeartRate": 50, "minHeartRate": 45, "maxHeartRate": 140])
        }
        let report = try await vault.engine(source).run(SyncOptions(datasets: [.heartRate]))

        #expect(report.succeeded)
        let days = Set(source.recorded.compactMap { $0.query["date"] })
        #expect(days.count == 14)
        #expect(days.min() == "2026-12-01")
        let state = try await vault.state(.heartRate)
        #expect(state.backfillDone)
        let rows = try await vault.count("SELECT COUNT(*) FROM heart_rate_daily")
        #expect(rows == 14)
    }

    @Test("Device data waits for the daily summary backfill when there is no floor yet")
    func perDayWaitsForFloor() async throws {
        let vault = try TestVault()
        let source = MockSource { _ in .noContent }
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.spo2]))

        #expect(source.recorded.count == 4)
        let state = try await vault.state(.spo2)
        #expect(!state.backfillDone)
    }

    @Test("Activities are archived with details and files, and unchanged ones are not fetched again")
    func activities() async throws {
        let vault = try TestVault()
        let catalog: [(Int, String)] = [(101, "2026-12-13 07:30:00"), (102, "2025-03-02 18:00:00")]
        let source = MockSource { request in
            switch request.path {
            case "/activitylist-service/activities/search/activities":
                let from = CalendarDate(request.query["startDate"]!)!
                let to = CalendarDate(request.query["endDate"]!)!
                let items: [JSONValue] = catalog.compactMap { id, start in
                    let day = CalendarDate(String(start.prefix(10)))!
                    guard day >= from, day <= to else { return nil }
                    return [
                        "activityId": .number(Double(id)),
                        "activityName": "Strength",
                        "startTimeLocal": .string(start),
                        "activityType": ["typeKey": "strength_training"],
                        "duration": 3600,
                        "summarizedExerciseSets": [["category": "BENCH_PRESS", "reps": 24, "sets": 3, "maxWeight": 60000, "volume": 1440000, "duration": 300000]],
                    ]
                }
                return .json(.array(items))
            case let path where path.hasSuffix("/workouts"):
                return .json([["workoutName": "Push", "steps": [["stepIndex": 0, "exerciseName": "BENCH_PRESS"]]]])
            case "/download-service/files/activity/101":
                return MockReply(status: 200, data: Data("PK-fit".utf8))
            case "/download-service/files/activity/102":
                throw GarminAPIError.http(status: 404, body: nil)
            default:
                return .json(["activityId": 1])
            }
        }
        let report = try await vault.engine(source).run(SyncOptions(datasets: [.activities]))

        #expect(report.succeeded)
        #expect(try await vault.count("SELECT COUNT(*) FROM activity") == 2)
        #expect(try await vault.count("SELECT COUNT(*) FROM exercise_set WHERE max_weight_kg = 60 AND volume_kg = 1440 AND duration_s = 300") == 2)
        #expect(try await vault.count("SELECT COUNT(*) FROM workout_step") == 2)
        #expect(try await vault.count("SELECT COUNT(*) FROM activity_file") == 1)
        #expect(try await vault.count("SELECT COUNT(*) FROM raw_payload WHERE dataset = 'activity_file_missing'") == 1)
        #expect(FileManager.default.fileExists(atPath: vault.paths.activityFile(id: 101).path))
        let state = try await vault.state(.activities)
        #expect(state.backfillDone)
        #expect(state.dataFloor == CalendarDate("2025-03-02"))

        let before = source.recorded.count
        vault.setToday("2026-12-15")
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.activities]))
        let after = source.recorded.dropFirst(before)
        #expect(after.count == 1)
        #expect(after.first?.path == "/activitylist-service/activities/search/activities")
    }

    @Test("Reference data is refreshed at most once per interval")
    func referenceRefresh() async throws {
        let vault = try TestVault()
        let source = MockSource { _ in .json(["measurementSystem": "metric", "timeZone": "Europe/Zurich"]) }
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.profile]))
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.profile]))
        #expect(source.recorded.count == 1)
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.profile], forceReference: true))
        #expect(source.recorded.count == 2)
        let zone = try await vault.database.writer.read { try String.fetchOne($0, sql: "SELECT value FROM profile WHERE key = 'time_zone'") }
        #expect(zone == "Europe/Zurich")
    }

    @Test("Once the history is complete, syncs are incremental even with reference data selected")
    func modeAfterBackfill() async throws {
        let vault = try TestVault()
        let source = MockSource { request in
            guard let range = request.pathRange else {
                return .json(["measurementSystem": "metric"])
            }
            return .json(.array(range.days.map { ["calendarDate": .string($0.description), "totalSteps": 1234] }))
        }
        let first = try await vault.engine(source, historyStart: "2026-11-01").run(SyncOptions(datasets: [.profile, .steps]))
        #expect(first.mode == .backfill)
        let second = try await vault.engine(source, historyStart: "2026-11-01").run(SyncOptions(datasets: [.profile, .steps]))
        #expect(second.mode == .incremental)
    }

    @Test("Placeholder Body Battery reports with null values are not counted as data")
    func bodyBatteryPlaceholders() async throws {
        let vault = try TestVault()
        let source = MockSource { request in
            let range = request.queryRange!
            return .json(.array(range.days.map { day in
                ["date": .string(day.description), "charged": nil, "drained": nil, "bodyBatteryValuesArray": [[1, nil], [2, nil]]]
            }))
        }
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.bodyBattery]))

        let state = try await vault.state(.bodyBattery)
        #expect(state.dataFloor == nil)
        #expect(state.backfillDone)
        #expect(source.recorded.count < 20)
    }

    @Test("Device data backfills stop at the daily summary floor")
    func deviceRangesStopAtFloor() async throws {
        let vault = try TestVault()
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate("2026-10-01")
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
        }
        let source = MockSource { request in
            let range = request.pathRange!
            return .json(.array(range.days.map { ["calendarDate": .string($0.description), "totalSteps": 0] }))
        }
        _ = try await vault.engine(source).run(SyncOptions(datasets: [.steps]))

        let earliest = source.recorded.compactMap { $0.pathRange?.lowerBound }.min()
        #expect(earliest == CalendarDate("2026-10-01"))
        let state = try await vault.state(.steps)
        #expect(state.backfillDone)
    }

    @Test("Sync refuses to start without a history choice")
    func requiresHistory() async throws {
        let vault = try TestVault()
        let source = MockSource { _ in .noContent }
        let engine = SyncEngine(database: vault.database, source: source, paths: vault.paths, settings: Settings())
        await #expect(throws: SyncError.self) {
            try await engine.run()
        }
    }

    @Test("Only one sync can hold the lock")
    func lockIsExclusive() throws {
        let vault = try TestVault()
        do {
            let first = try SyncLock(url: vault.paths.syncLock)
            #expect(throws: SyncError.self) {
                _ = try SyncLock(url: vault.paths.syncLock)
            }
            withExtendedLifetime(first) {}
        }
        let again = try SyncLock(url: vault.paths.syncLock)
        withExtendedLifetime(again) {}
    }
}
