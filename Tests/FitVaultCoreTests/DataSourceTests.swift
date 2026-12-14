import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Data sources")
struct DataSourceTests {
    static func seedFloor(_ vault: TestVault, _ day: String) async throws {
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate(day)
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
        }
    }

    static func personal() -> MockSource {
        MockSource { request in
            .json(["calendarDate": .string(request.query["date"] ?? ""), "restingHeartRate": 50, "minHeartRate": 45, "maxHeartRate": 140])
        }
    }

    static func web() -> MockSource {
        MockSource { request in
            guard let day = request.query["date"].flatMap({ CalendarDate($0) }) else {
                throw GarminAPIError.http(status: 404, body: nil)
            }
            return .json(stepsChart(day, total: 960))
        }
    }

    @Test("Connect web datasets stay off until Connect web is turned on, and run last")
    func webOffByDefault() {
        var settings = Settings()
        #expect(!settings.isEnabled(.stepsIntraday))
        #expect(settings.isEnabled(.heartRate))
        settings.connectWebEnabled = true
        #expect(settings.isEnabled(.stepsIntraday))
        settings.datasetOverrides[Dataset.stepsIntraday.rawValue] = false
        #expect(!settings.isEnabled(.stepsIntraday))
        let firstWeb = Dataset.allCases.firstIndex { $0.source == .connectWeb }
        #expect(firstWeb != nil)
        #expect(Dataset.allCases[(firstWeb ?? 0)...].allSatisfy { $0.source == .connectWeb })
    }

    @Test("Old settings files load with Connect web off")
    func oldSettingsDecode() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
        #expect(!settings.connectWebEnabled)
        #expect(settings.connectWebRequestInterval == 1)
        #expect(settings.connectWebRestoreArchived)
        #expect(settings.connectWebRestoresPerDay == 20)
    }

    @Test("A sync with Connect web off makes no Connect web requests")
    func webOffSync() async throws {
        let vault = try TestVault()
        try await Self.seedFloor(vault, "2026-12-01")
        let web = Self.web()
        let report = try await vault.engine(Self.personal(), webSource: web, webEnabled: false).run(SyncOptions(backfill: false))

        #expect(web.recorded.isEmpty)
        #expect(report.skipped.isEmpty)
        #expect(report.sourceErrors.isEmpty)
    }

    @Test("The history counts as complete without Connect web datasets")
    func historyIgnoresWeb() {
        var settings = Settings()
        settings.connectWebEnabled = true
        var states: [String: SyncState] = [:]
        for dataset in Dataset.allCases where dataset.source == .personalAPI {
            var state = SyncState(dataset: dataset.rawValue)
            state.backfillDone = true
            states[dataset.rawValue] = state
        }
        #expect(VaultStatus(states: states, tables: [], rawPayloads: 0, activityFiles: 0, lastRun: nil).historyComplete(settings))
        states[Dataset.heartRate.rawValue]?.backfillDone = false
        #expect(!VaultStatus(states: states, tables: [], rawPayloads: 0, activityFiles: 0, lastRun: nil).historyComplete(settings))
    }

    @Test("Connect web datasets are skipped cleanly when there is no session")
    func skippedWithoutSession() async throws {
        let vault = try TestVault()
        let events = Locked<[String]>([])
        let report = try await vault.engine(Self.personal(), webEnabled: true).run(SyncOptions(datasets: [.heartRate, .stepsIntraday])) { event in
            if case .datasetSkipped(let dataset, let reason) = event {
                events.withValue { $0.append("\(dataset.rawValue): \(reason)") }
            }
        }

        #expect(report.succeeded)
        #expect(report.skipped == [.stepsIntraday: "Sign in to Garmin Connect."])
        #expect(report.failures.isEmpty)
        #expect(events.current == ["stepsIntraday: Sign in to Garmin Connect."])
        let rows = try await vault.count("SELECT COUNT(*) FROM sync_state WHERE dataset = 'stepsIntraday'")
        #expect(rows == 0)
    }

    @Test("A Connect web problem stops only Connect web", arguments: [ConnectWebError.signInRequired, .rateLimited, .blocked(status: 403)])
    func webErrorsStayContained(error: ConnectWebError) async throws {
        let vault = try TestVault()
        try await Self.seedFloor(vault, "2026-12-01")
        let source = Self.personal()
        let web = MockSource { _ in throw error }
        let report = try await vault.engine(source, webSource: web).run(SyncOptions(datasets: [.heartRate, .stepsIntraday]))

        #expect(report.aborted == nil)
        #expect(report.sourceErrors[.connectWeb] == error.errorDescription)
        #expect(Array(report.failures.keys) == [.stepsIntraday])
        #expect(!report.succeeded)
        #expect(web.recorded.count == 1)
        #expect(source.recorded.count == 14)
        let heartRate = try await vault.state(.heartRate)
        #expect(heartRate.backfillDone)
        let steps = try await vault.state(.stepsIntraday)
        #expect(steps.lastError != nil)
    }

    @Test("A Personal API stop still lets Connect web datasets run")
    func personalStopKeepsWeb() async throws {
        let vault = try TestVault()
        let source = MockSource { _ in throw GarminAPIError.unauthorized }
        let web = Self.web()
        let report = try await vault.engine(source, webSource: web).run(SyncOptions(datasets: [.dailySummaries, .sleep, .stepsIntraday]))

        #expect(report.aborted != nil)
        #expect(report.sourceErrors.isEmpty)
        #expect(source.recorded.count == 1)
        #expect(report.skipped[.sleep] == report.aborted)
        #expect(web.recorded.count == 4)
        let steps = try await vault.state(.stepsIntraday)
        #expect(steps.lastSuccessAt != nil)
        #expect(!steps.backfillDone)
    }

    @Test("15-minute steps stop at the daily summary data floor")
    func stepsRespectFloor() async throws {
        let vault = try TestVault()
        try await Self.seedFloor(vault, "2026-12-01")
        let web = Self.web()
        let report = try await vault.engine(Self.personal(), webSource: web).run(SyncOptions(datasets: [.stepsIntraday]))

        #expect(report.succeeded)
        #expect(report.requests == 14)
        let days = Set(web.recorded.compactMap { $0.query["date"] })
        #expect(days.count == 14)
        #expect(days.min() == "2026-12-01")
        #expect(web.recorded.allSatisfy { $0.path == "/wellness-service/wellness/dailySummaryChart" })
        let state = try await vault.state(.stepsIntraday)
        #expect(state.backfillDone)
        let raw = try await vault.count("SELECT COUNT(*) FROM raw_payload WHERE dataset = 'stepsIntraday'")
        #expect(raw == 14)
    }
}
