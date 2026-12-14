import Foundation
import GarminPersonalAPI
import Testing
@testable import FitVaultCore

@Suite("Connect web pace and estimates")
struct ConnectWebPaceTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let hour: TimeInterval = 3600

    static func at(hours: Double) -> Date {
        now.addingTimeInterval(hours * hour)
    }

    static func progress(remaining: Int, recent: [Double] = [], pausedUntil: Date? = nil) -> RestoreProgress {
        RestoreProgress(restored: 0, waiting: 0, remaining: remaining, unavailable: 0, pausedUntil: pausedUntil, recentRequests: recent.map(at(hours:)))
    }

    static func settings(perDay: Int = 3, restore: Bool = true, enabled: Bool = true) -> Settings {
        var settings = Settings()
        settings.connectWebEnabled = enabled
        settings.connectWebRestoreArchived = restore
        settings.connectWebRestoresPerDay = perDay
        return settings
    }

    static let signedIn = ConnectWebState(enabled: true, session: .signedIn)

    @Test("Restores fill free slots first, then each slot again a day after its last request")
    func finishUsesRollingSlots() {
        let progress = Self.progress(remaining: 4, recent: [-20, -10, -30])
        #expect(progress.requestsUsed(now: Self.now) == 2)
        #expect(progress.nextRequestAt(perDay: 3, now: Self.now) == nil)
        #expect(progress.estimatedFinish(perDay: 3, now: Self.now) == Self.at(hours: 24))
        #expect(Self.progress(remaining: 1, recent: [-20, -10]).estimatedFinish(perDay: 3, now: Self.now) == Self.now)
        #expect(Self.progress(remaining: 3, recent: [-20, -10]).estimatedFinish(perDay: 3, now: Self.now) == Self.at(hours: 14))
        #expect(Self.progress(remaining: 7, recent: [-20, -10]).estimatedFinish(perDay: 3, now: Self.now) == Self.at(hours: 48))
    }

    @Test("A used-up quota frees up when the oldest request in the window turns a day old")
    func nextRequestAfterQuota() {
        let progress = Self.progress(remaining: 5, recent: [-23, -20, -2])
        #expect(progress.nextRequestAt(perDay: 3, now: Self.now) == Self.at(hours: 1))
        #expect(progress.nextRequestAt(perDay: 2, now: Self.now) == Self.at(hours: 4))
        #expect(progress.estimatedFinish(perDay: 3, now: Self.now) == Self.at(hours: 28))
    }

    @Test("Garmin's pauses push the estimate back")
    func pausesDelayFinish() {
        let paused = Self.progress(remaining: 1, pausedUntil: Self.at(hours: 5))
        #expect(paused.estimatedFinish(perDay: 3, now: Self.now) == Self.at(hours: 5))
        #expect(paused.estimatedFinish(perDay: 3, now: Self.now, notBefore: Self.at(hours: 6)) == Self.at(hours: 6))
        #expect(Self.progress(remaining: 0).estimatedFinish(perDay: 3, now: Self.now) == nil)
        #expect(Self.progress(remaining: 2).estimatedFinish(perDay: 0, now: Self.now) == nil)
    }

    @Test("A Garmin rate limit shows as a throttle and delays the restore estimate")
    func rateLimit() {
        let state = ConnectWebState(enabled: true, session: .coolingDown(until: Self.at(hours: 6)))
        let pace = ConnectWebPace(state: state, progress: Self.progress(remaining: 1), settings: Self.settings(), now: Self.now)
        #expect(pace.throttles == [ConnectWebThrottle(reason: .rateLimited, until: Self.at(hours: 6))])
        #expect(pace.garminThrottle?.reason == .rateLimited)
        #expect(pace.restoreFinish == Self.at(hours: 6))

        let later = ConnectWebPace(state: state, progress: nil, settings: Self.settings(), now: Self.at(hours: 7))
        #expect(later.throttles.isEmpty)
    }

    @Test("Garmin's restore limit and FitVault's own quota show as separate throttles")
    func restoreThrottles() {
        let refused = ConnectWebPace(
            state: Self.signedIn,
            progress: Self.progress(remaining: 4, recent: [-1], pausedUntil: Self.at(hours: 23)),
            settings: Self.settings(),
            now: Self.now
        )
        #expect(refused.throttles == [ConnectWebThrottle(reason: .restoresRefused, until: Self.at(hours: 23))])
        #expect(refused.restoresUsed == 1)

        let quota = ConnectWebPace(state: Self.signedIn, progress: Self.progress(remaining: 4, recent: [-23, -20, -2]), settings: Self.settings(), now: Self.now)
        #expect(quota.throttles == [ConnectWebThrottle(reason: .restoreQuotaUsed, until: Self.at(hours: 1))])
        #expect(quota.garminThrottle == nil)
        #expect(quota.restoresUsed == 3)

        let done = ConnectWebPace(state: Self.signedIn, progress: Self.progress(remaining: 0, recent: [-23, -20, -2]), settings: Self.settings(), now: Self.now)
        #expect(done.throttles.isEmpty)
        #expect(done.restoreFinish == nil)
    }

    @Test("Nothing about restores is shown while restoring is off")
    func restoreOff() {
        let pace = ConnectWebPace(
            state: Self.signedIn,
            progress: Self.progress(remaining: 4, recent: [-23, -20, -2], pausedUntil: Self.at(hours: 3)),
            settings: Self.settings(restore: false),
            now: Self.now
        )
        #expect(pace.throttles.isEmpty)
        #expect(pace.restore == nil)
        #expect(pace.restoreFinish == nil)
        #expect(pace.restoresUsed == 0)
    }

    @Test("The request pace never drops below half a second")
    func requestPace() {
        var settings = Self.settings()
        settings.connectWebRequestInterval = 0.1
        #expect(ConnectWebPace(state: nil, progress: nil, settings: settings, now: Self.now).requestInterval == 0.5)
        settings.connectWebRequestInterval = 2
        #expect(settings.connectWebPace == 2)
    }

    @Test("Download estimates start from the configured pace and then use the measured one")
    func downloadEstimate() {
        var estimate = DownloadEstimate(target: CalendarDate("2026-06-01")!, secondsPerDay: 1)
        #expect(estimate.secondsLeft(after: CalendarDate("2026-06-11")!, now: Self.now) == 10)
        #expect(estimate.secondsLeft(after: CalendarDate("2026-06-06")!, now: Self.now.addingTimeInterval(10)) == 10)
        #expect(estimate.secondsLeft(after: CalendarDate("2026-06-01")!, now: Self.now.addingTimeInterval(20)) == 0)
        #expect(estimate.secondsLeft(after: CalendarDate("2026-05-30")!, now: Self.now.addingTimeInterval(21)) == 0)
    }
}
