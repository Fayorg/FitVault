import Foundation
import GarminConnectWeb
import GarminPersonalAPI
import GRDB
import Testing
@testable import FitVaultCore

@Suite("Archived day restore")
struct ArchiveRestoreTests {
    static let start = "2026-06-01"
    static let hotFrom = CalendarDate("2026-10-01")!
    static let noSteps = "2026-09-27"

    static func vault() async throws -> TestVault {
        let vault = try TestVault()
        var summaries = SyncState(dataset: Dataset.dailySummaries.rawValue)
        summaries.dataFloor = CalendarDate(start)
        summaries.backfillDone = true
        try await vault.database.writer.write { [summaries] db in
            try summaries.save(db, now: Date())
            for day in (CalendarDate(start)!...CalendarDate("2026-12-14")!).days {
                try db.execute(sql: "INSERT INTO daily_summary (date, steps) VALUES (?, ?)", arguments: [day.description, day.description == noSteps ? 0 : 960])
            }
        }
        return vault
    }

    static func web(restored: Locked<Set<String>>, restore: @escaping @Sendable (CalendarDate) throws -> ConnectWebRestoreStatus) -> MockSource {
        MockSource(handler: { request in
            let date = request.query["date"] ?? ""
            let day = CalendarDate(date)!
            if day >= hotFrom || restored.current.contains(date) {
                return .json(stepsChart(day, total: date == noSteps ? 0 : 960))
            }
            return .json(stepsChart(day, steps: Array(repeating: 0, count: 95)))
        }, restore: restore)
    }

    static func settings(perDay: Int, enabled: Bool = true) -> Settings {
        var settings = Settings()
        settings.connectWebRestoresPerDay = perDay
        settings.connectWebRestoreArchived = enabled
        return settings
    }

    static func later(_ vault: TestVault, hours: Double) {
        vault.clock.withValue { $0 = $0.addingTimeInterval(hours * 3600) }
    }

    static func run(_ vault: TestVault, _ web: MockSource, perDay: Int, enabled: Bool = true) async throws -> SyncReport {
        try await vault.engine(MockSource { _ in .noContent }, webSource: web, historyStart: start, settings: settings(perDay: perDay, enabled: enabled))
            .run(SyncOptions(datasets: [.stepsIntraday]))
    }

    static func statuses(_ vault: TestVault) async throws -> [String: String] {
        try await vault.database.writer.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT date, status FROM connect_web_restore").map { row -> (String, String) in
                (row["date"], row["status"])
            })
        }
    }

    @Test("Archived days are restored a few a day, newest first, and downloaded right after the request")
    func restoresSlowly() async throws {
        let vault = try await Self.vault()
        let restored = Locked<Set<String>>([])
        let web = Self.web(restored: restored) { day in
            restored.withValue { _ = $0.insert(day.description) }
            return .submitted
        }

        let first = try await Self.run(vault, web, perDay: 5)
        #expect(first.restore == RestoreSummary(requested: 5, restored: 5))
        #expect(web.restores.current.map(\.description) == ["2026-09-30", "2026-09-29", "2026-09-28", "2026-09-26", "2026-09-25"])

        Self.later(vault, hours: 3)
        let second = try await Self.run(vault, web, perDay: 5)
        #expect(second.restore == RestoreSummary())
        #expect(web.restores.current.count == 5)
        #expect(try await vault.count("SELECT SUM(steps) FROM steps_interval WHERE date = '2026-09-30'") == 960)
        #expect(try await vault.state(.stepsIntraday).dataFloor == CalendarDate("2026-09-25"))

        Self.later(vault, hours: 22)
        let third = try await Self.run(vault, web, perDay: 5)
        #expect(third.restore?.requested == 5)
        #expect(web.restores.current.dropFirst(5).map(\.description) == ["2026-09-24", "2026-09-23", "2026-09-22", "2026-09-21", "2026-09-20"])

        let progress = try await vault.database.writer.read { db in
            try ArchiveRestore.progress(db, start: CalendarDate(Self.start)!, today: CalendarDate("2026-12-15")!, now: vault.clock.current)
        }
        #expect(progress.restored == 10)
        #expect(progress.waiting == 0)
        #expect(progress.remaining == (CalendarDate(Self.start)!...CalendarDate("2026-09-19")!).dayCount)
        let now = vault.clock.current
        let nextDay = try #require(progress.nextRequestAt(perDay: 5, now: now))
        let finish = try #require(progress.estimatedFinish(perDay: 5, now: now))
        #expect(progress.requestsUsed(now: now) == 5)
        #expect(abs(nextDay.timeIntervalSince(now) - 86_400) < 1)
        #expect(abs(finish.timeIntervalSince(now) - 86_400 * Double(1 + (progress.remaining - 1) / 5)) < 1)
    }

    @Test("Garmin's daily limit pauses restore requests for a day")
    func dailyLimit() async throws {
        let vault = try await Self.vault()
        let restored = Locked<Set<String>>([])
        let calls = Locked(0)
        let web = Self.web(restored: restored) { day in
            calls.withValue { $0 += 1 }
            if calls.current == 3 {
                return .denied
            }
            restored.withValue { _ = $0.insert(day.description) }
            return .submitted
        }

        let first = try await Self.run(vault, web, perDay: 20)
        #expect(first.restore == RestoreSummary(requested: 2, restored: 2, limitReached: true))
        #expect(web.restores.current.count == 3)

        Self.later(vault, hours: 3)
        let paused = try await Self.run(vault, web, perDay: 20)
        #expect(paused.restore == RestoreSummary(limitReached: true))
        #expect(web.restores.current.count == 3)

        Self.later(vault, hours: 22)
        _ = try await Self.run(vault, web, perDay: 20)
        #expect(web.restores.current.dropFirst(3).first?.description == "2026-09-28")
        #expect(web.restores.current.count == 3 + 20)
    }

    @Test("Days Garmin has nothing for, days without steps and recent days are never requested")
    func skipsHopelessDays() async throws {
        let vault = try await Self.vault()
        let web = Self.web(restored: Locked([])) { day in
            day.description == "2026-09-30" ? .noFiles : .submitted
        }
        let first = try await Self.run(vault, web, perDay: 2)
        #expect(first.restore == RestoreSummary(requested: 1, unavailable: 1))

        Self.later(vault, hours: 25)
        _ = try await Self.run(vault, web, perDay: 2)
        let asked = web.restores.current.map(\.description)
        #expect(asked == ["2026-09-30", "2026-09-29", "2026-09-28", "2026-09-26"])
        #expect(!asked.contains(Self.noSteps))
        #expect(try await Self.statuses(vault)["2026-09-30"] == "unavailable")
    }

    @Test("A restore that never shows up is asked again twice, then given up")
    func givesUp() async throws {
        let vault = try await Self.vault()
        let web = Self.web(restored: Locked([])) { _ in .submitted }
        _ = try await Self.run(vault, web, perDay: 1)
        for _ in 0..<3 {
            Self.later(vault, hours: 49)
            _ = try await Self.run(vault, web, perDay: 1)
        }

        #expect(web.restores.current.map(\.description) == ["2026-09-30", "2026-09-30", "2026-09-30", "2026-09-29"])
        let statuses = try await Self.statuses(vault)
        #expect(statuses["2026-09-30"] == "unavailable")
        #expect(statuses["2026-09-29"] == "requested")
    }

    @Test("Nothing is requested while restoring is off")
    func off() async throws {
        let vault = try await Self.vault()
        let web = Self.web(restored: Locked([])) { _ in .submitted }
        let report = try await Self.run(vault, web, perDay: 20, enabled: false)

        #expect(report.restore == nil)
        #expect(web.restores.current.isEmpty)
    }

    @Test("Restore problems never stop the rest of the sync")
    func problemsStayContained() async throws {
        let vault = try await Self.vault()
        let missing = Self.web(restored: Locked([])) { _ in throw GarminAPIError.http(status: 404, body: nil) }
        let report = try await Self.run(vault, missing, perDay: 20)
        #expect(report.failures.isEmpty)
        #expect(report.restore?.problem != nil)
        #expect(missing.restores.current.count == 1)

        let signedOut = try await Self.vault()
        let expired = Self.web(restored: Locked([])) { _ in throw ConnectWebError.signInRequired }
        let stopped = try await Self.run(signedOut, expired, perDay: 20)
        #expect(stopped.aborted == nil)
        #expect(stopped.sourceErrors[.connectWeb] == ConnectWebError.signInRequired.errorDescription)
        #expect(try await signedOut.state(.stepsIntraday).backfillDone)
    }
}
